import AppKit
import LayoutEngine
import SwiftUI

/// Where things sit on the Home Screen, in points. The proportions were measured from the Home
/// Screen previews of an iPhone 18 Pro Max (440 × 956 pt, 80 pt icons) and a 12.9-inch iPad Pro
/// (1024 × 1366 pt, 68 pt icons).
struct ScreenGeometry {
    let metrics: HomeScreenMetrics

    var width: Double { metrics.screenWidth }
    var height: Double { metrics.screenHeight }
    var icon: Double { metrics.iconSize }
    var isPad: Bool { metrics.isPad }
    /// The left edge of the first column's icons.
    var inset: Double {
        isPad ? (width - Double(metrics.columns - 1) * pitch - icon) / 2 : width * 25 / 440
    }
    /// The top edge of the first row's icons.
    var top: Double {
        isPad ? height * 619 / 1366 - Double(metrics.rows - 1) * pitch / 2 - icon / 2 : height * 93 / 956
    }
    var pitch: Double {
        if isPad { return metrics.padCell.pitch }
        return metrics.columns > 1 ? (width - 2 * inset - icon) / Double(metrics.columns - 1) : 0
    }
    var cornerRadius: Double { isPad ? width * 18 / 1024 : width * 55 / 440 }
    var widgetRadius: Double { isPad ? metrics.padCell.widget * 0.17 : 22 * icon / 80 }
    var dotsY: Double { isPad ? dock(of: 1).minY - 24 : height * 780 / 956 }
    /// Large icons (iOS 18 and later) hide app names.
    var showsNames: Bool { icon < 70 }
    /// The screen heights of iPhones with a Dynamic Island. Older ones have a notch, or a Home button.
    var hasIsland: Bool { [852, 874, 912, 932, 956].contains(height) }

    /// The dock with that many items in it: an iPhone's is always as wide, an iPad's fits them.
    func dock(of count: Int) -> CGRect {
        guard isPad else {
            let x = width * 15 / 440
            return CGRect(x: x, y: height * 822 / 956, width: width - 2 * x, height: height * 115 / 956)
        }
        let row = dockRow(count)
        let dockWidth = min(width - 42, row.length + 144)
        return CGRect(x: (width - dockWidth) / 2, y: height - 21 - icon * 1.54, width: dockWidth, height: icon * 1.54)
    }

    /// An app, folder or web clip fills its cell's icon. An iPad's widgets reach past it.
    func frame(_ cell: Cell, _ span: Span, isWidget: Bool = false) -> CGRect {
        let side = isPad && isWidget ? metrics.padCell.widget : icon
        let past = (side - icon) / 2
        return CGRect(x: inset + Double(cell.column) * pitch - past, y: top + Double(cell.row) * pitch - past,
                      width: Double(span.columns - 1) * pitch + side, height: Double(span.rows - 1) * pitch + side)
    }

    /// Dock icons are spaced a little tighter than the grid and centered.
    func dockFrame(_ index: Int, of count: Int) -> CGRect {
        let row = dockRow(count)
        return CGRect(x: (width - row.length) / 2 + Double(index) * row.spacing, y: dock(of: count).midY - row.icon / 2,
                      width: row.icon, height: row.icon)
    }

    /// How far an item's drop zone reaches past it: halfway to the next one.
    func reach(isWidget: Bool = false) -> Double {
        (pitch - (isPad && isWidget ? metrics.padCell.widget : icon)) / 2
    }

    func dockReach(of count: Int) -> Double {
        let row = dockRow(count)
        return (row.spacing - row.icon) / 2
    }

    /// The dock's icons. An iPad makes them smaller when they don't fit.
    private func dockRow(_ count: Int) -> (icon: Double, spacing: Double, length: Double) {
        let spacing = isPad ? icon * 88 / 68 : pitch * 0.95
        let length = Double(max(count, 1) - 1) * spacing + icon
        let fit = isPad ? min(1, (width - 42 - icon * 0.54) / length) : 1
        return (icon * fit, spacing * fit, length * fit)
    }
}

extension CGSize {
    static func * (size: CGSize, scale: Double) -> CGSize {
        CGSize(width: size.width * scale, height: size.height * scale)
    }
}

/// Where icons come from: the cache, and the device when it's connected and the layout
/// shown is its latest.
struct IconSource {
    let assets: DeviceAssets
    let udid: String
    let fetches: Bool
    /// The device's read count, so icons that failed try again after a read.
    let epoch: Int
}

/// Everything a page needs to draw.
struct RenderContext {
    let layout: LayoutEngine.Layout
    let appNames: [String: String]
    let geometry: ScreenGeometry
    let scale: Double
    let wallpaper: NSImage?
    let source: IconSource
    /// Marks on changed items, by identity.
    var highlights: [String: ChangeMark] = [:]
    /// Per page: cells of items placed apart from the others, by SpringBoard id.
    var pins: [[String: Int]] = []
    /// Names under icons even where the phone hides them.
    var showsNames = false

    func title(_ item: Item) -> String {
        layout.title(of: item, appNames: appNames)
    }
}

/// One Home Screen page as the phone shows it, dock included.
struct PageView: View {
    let page: Int
    let context: RenderContext

    var body: some View {
        let g = context.geometry
        let s = context.scale
        let items = context.layout.pages[page]
        let spans = items.map { $0.span(on: g.metrics) }
        let cells = cells(items, spans)
        let dock = context.layout.dock
        ZStack(alignment: .topLeading) {
            Wallpaper(image: context.wallpaper, size: CGSize(width: g.width * s, height: g.height * s))
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let isWidget = if case .widget = item.kind { true } else { false }
                let frame = g.frame(cells[index], spans[index], isWidget: isWidget)
                ItemView(item: item, size: CGSize(width: frame.width * s, height: frame.height * s), context: context)
                    .offset(x: frame.minX * s, y: frame.minY * s)
            }
            HStack(spacing: 8 * s) {
                ForEach(0..<context.layout.pages.count, id: \.self) { index in
                    Circle()
                        .fill(.white.opacity(index == page ? 0.95 : 0.4))
                        .frame(width: 7 * s, height: 7 * s)
                }
            }
            .frame(width: g.width * s)
            .offset(y: g.dotsY * s)
            DockShelf(geometry: g, count: dock.count, scale: s)
            ForEach(Array(dock.enumerated()), id: \.offset) { index, item in
                let frame = g.dockFrame(index, of: dock.count)
                ItemView(item: item, size: CGSize(width: frame.width * s, height: frame.height * s), context: context, inDock: true)
                    .offset(x: frame.minX * s, y: frame.minY * s)
            }
        }
        .frame(width: g.width * s, height: g.height * s, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: g.cornerRadius * s, style: .continuous))
        .id(context.layout.pages[page].map(\.identity))
    }

    /// Items in line, and pinned ones at their cells when the pins fit.
    private func cells(_ items: [Item], _ spans: [Span]) -> [Cell] {
        let columns = context.geometry.metrics.columns
        let pins = page < context.pins.count ? context.pins[page] : [:]
        var byIndex: [Int: Cell] = [:]
        for (index, item) in items.enumerated() {
            if let id = item.raw["displayIdentifier"]?.string ?? item.raw["bundleIdentifier"]?.string, let number = pins[id] {
                byIndex[index] = Cell(number: number, columns: columns)
            }
        }
        return arrange(spans, pins: byIndex, columns: columns) ?? placeOnGrid(spans, columns: columns)
    }
}

/// The glass under the dock's icons.
struct DockShelf: View {
    let geometry: ScreenGeometry
    let count: Int
    let scale: Double

    var body: some View {
        let dock = geometry.dock(of: count)
        RoundedRectangle(cornerRadius: dock.height * 0.33 * scale, style: .continuous)
            .fill(.white.opacity(0.22))
            .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
            .frame(width: dock.width * scale, height: dock.height * scale)
            .offset(x: dock.minX * scale, y: dock.minY * scale)
    }
}

/// The Home Screen preview SpringBoard sends shows page 1's icons, so it's only shown as a
/// blurred backdrop. `DeviceAssets` blurs it once.
struct Wallpaper: View {
    let image: NSImage?
    let size: CGSize

    var body: some View {
        Group {
            if let image {
                // SpringBoard's wallpaper is a render of page 1, icons and all: blur them out so
                // empty spots on every page look empty.
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: size.width * 0.05, opaque: true)
                    .overlay(Color.black.opacity(0.12))
                    .accessibilityHidden(true)
            } else {
                LinearGradient(colors: [Color(white: 0.32), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

struct ItemView: View {
    let item: Item
    let size: CGSize
    let context: RenderContext
    var inDock = false
    /// Off in the editor, which handles clicks itself.
    var interactive = true
    @State private var showsFolder = false

    var body: some View {
        let title = context.title(item)
        let s = context.scale
        content(title)
            .frame(width: size.width, height: size.height)
            .overlay {
                if let mark = context.highlights[item.identity] {
                    RoundedRectangle(cornerRadius: cornerRadius + 4 * s, style: .continuous)
                        .strokeBorder(mark.color, lineWidth: max(2, 4 * s))
                        .padding(-4 * s)
                }
            }
            .overlay(alignment: .topTrailing) {
                // The kind of change as a shape too, not by color alone.
                if let mark = context.highlights[item.identity] {
                    ChangeBadge(mark: mark, size: max(13, 24 * s))
                        .offset(x: 10 * s, y: -10 * s)
                }
            }
            .overlay(alignment: .top) {
                if (context.geometry.showsNames || context.showsNames) && !inDock && !isWidget {
                    Text(title)
                        .font(.system(size: max(9, 12 * s)))
                        .lineLimit(1)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                        .frame(width: context.geometry.pitch * s)
                        .offset(y: size.height + 3 * s)
                        // VoiceOver says it with the icon.
                        .accessibilityHidden(true)
                }
            }
            .help(title)
            .modifier(SpokenAs(words: interactive && item.kind.folderPages == nil ? spokenName(title) : nil))
    }

    /// What VoiceOver says for anything but a folder: the name, and what kind of item when it isn't an app.
    private func spokenName(_ title: String) -> String {
        switch item.kind {
        case .offloadedApp: "\(title), offloaded"
        case .widget(_, let gridSize): "\(title), \(WidgetView.kind(of: item, gridSize: gridSize))"
        default: title
        }
    }

    private var isWidget: Bool {
        if case .widget = item.kind { true } else { false }
    }

    private var cornerRadius: Double {
        isWidget ? context.geometry.widgetRadius * context.scale : size.width * 0.225
    }

    @ViewBuilder private func content(_ title: String) -> some View {
        switch item.kind {
        case .app(let id):
            IconView(id: id, modified: item.raw["iconModDate"]?.date, title: title, size: size.width, source: context.source)
        case .offloadedApp(let id):
            IconView(id: id, modified: nil, title: title, size: size.width, source: context.source)
                .opacity(0.55)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: size.width * 0.22, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                }
        case .webClip:
            IconView(id: item.raw["displayIdentifier"]?.string ?? "", modified: item.raw["iconModDate"]?.date,
                     title: title, size: size.width, source: context.source, fallbackSymbol: "globe")
        case .folder(let pages):
            if interactive {
                Button { showsFolder = true } label: {
                    FolderIcon(pages: pages, size: size.width, context: context)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title), folder")
                .popover(isPresented: $showsFolder) {
                    FolderContents(title: title, pages: pages, context: context)
                }
            } else {
                FolderIcon(pages: pages, size: size.width, context: context)
            }
        case .widget(_, let gridSize):
            WidgetView(item: item, title: title, gridSize: gridSize, size: size, context: context)
        case .unknown:
            RoundedRectangle(cornerRadius: size.width * 0.225, style: .continuous)
                .fill(.quaternary)
                .overlay { Image(systemName: "questionmark").foregroundStyle(.secondary) }
        }
    }
}

/// Makes a view one thing to VoiceOver, with these words. Without any it stays as it is: a folder
/// is a button with a name of its own, and the editor names its items itself.
private struct SpokenAs: ViewModifier {
    let words: String?

    func body(content: Content) -> some View {
        if let words {
            content.accessibilityElement(children: .ignore).accessibilityLabel(words)
        } else {
            content
        }
    }
}

struct IconView: View {
    let id: String
    let modified: Date?
    let title: String
    let size: Double
    let source: IconSource
    var fallbackSymbol: String?
    @State private var loaded: (key: String, image: NSImage?)?

    var body: some View {
        let key = "\(source.udid)|\(id)|\(modified.map { "\($0.timeIntervalSinceReferenceDate)" } ?? "none")"
        let image = source.assets.cachedIcon(source.udid, id: id, modified: modified)
            ?? (loaded?.key == key ? loaded?.image : nil)
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else if !title.isEmpty || fallbackSymbol != nil {
                Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.85))
                if let fallbackSymbol {
                    Image(systemName: fallbackSymbol).font(.system(size: size * 0.45)).foregroundStyle(.secondary)
                } else {
                    Text(title.prefix(1)).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .task(id: "\(key)|\(source.fetches)|\(source.epoch)") {
            let image = await source.assets.icon(source.udid, id: id, modified: modified, fetch: source.fetches)
            loaded = (key, image)
        }
    }
}

/// A folder as the phone draws it: up to nine of its first page's icons.
private struct FolderIcon: View {
    let pages: [[Item]]
    let size: Double
    let context: RenderContext

    var body: some View {
        let items = Array((pages.first ?? []).prefix(9))
        let mini = size * 0.21
        let gap = size * 0.065
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(.white.opacity(0.22))
            .overlay {
                VStack(spacing: gap) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: gap) {
                            ForEach(0..<3, id: \.self) { column in
                                let index = row * 3 + column
                                if index < items.count {
                                    MiniIcon(item: items[index], size: mini, context: context)
                                } else {
                                    Color.clear.frame(width: mini, height: mini)
                                }
                            }
                        }
                    }
                }
            }
    }
}

private struct MiniIcon: View {
    let item: Item
    let size: Double
    let context: RenderContext

    var body: some View {
        switch item.kind {
        case .app(let id), .offloadedApp(let id):
            IconView(id: id, modified: item.raw["iconModDate"]?.date, title: context.title(item), size: size,
                     source: context.source)
        case .webClip:
            IconView(id: item.raw["displayIdentifier"]?.string ?? "", modified: item.raw["iconModDate"]?.date,
                     title: context.title(item), size: size, source: context.source, fallbackSymbol: "globe")
        default:
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).fill(.quaternary)
                .frame(width: size, height: size)
        }
    }
}

private struct FolderContents: View {
    let title: String
    let pages: [[Item]]
    let context: RenderContext

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            ForEach(pages.indices, id: \.self) { page in
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(72), spacing: 10), count: context.geometry.metrics.folderColumns),
                          spacing: 12) {
                    ForEach(Array(pages[page].enumerated()), id: \.offset) { _, item in
                        VStack(spacing: 4) {
                            MiniIcon(item: item, size: 52, context: context)
                            Text(context.title(item)).font(.caption).lineLimit(1)
                        }
                        .help(context.title(item))
                    }
                }
                if page < pages.count - 1 { Divider() }
            }
        }
        .padding(16)
    }
}

/// Widgets render on the phone only; this shows which app's widget sits where, and its size, on
/// the glass folders and the dock are drawn with.
private struct WidgetView: View {
    let item: Item
    let title: String
    let gridSize: String?
    let size: CGSize
    let context: RenderContext

    /// "Medium widget", or "Large stack".
    static func kind(of item: Item, gridSize: String?) -> String {
        "\(gridSize == "extraLarge" ? "Extra large" : gridSize?.capitalized ?? "") \(item.raw["elements"] == nil ? "widget" : "stack")"
    }

    var body: some View {
        let g = context.geometry
        // The words' size: a small widget is about as big on an iPad as on an iPhone.
        let s = context.scale * (g.isPad ? g.metrics.padCell.widget / 165 : g.icon / 80)
        let app = item.widgetAppID
        let shape = RoundedRectangle(cornerRadius: g.widgetRadius * context.scale, style: .continuous)
        shape
            .fill(.black.opacity(0.42))
            .overlay {
                // The app's icon again, large and faint, so the widget has its app's colors.
                if let app {
                    let side = size.height * 1.15
                    IconView(id: app, modified: nil, title: "", size: side, source: context.source)
                        .rotationEffect(.degrees(-8))
                        .opacity(0.28)
                        .offset(x: size.width / 2 - side * 0.3, y: size.height * 0.16)
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.5) }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 8 * s) {
                    if let app {
                        IconView(id: app, modified: nil, title: title, size: 26 * s, source: context.source)
                    }
                    Text(title).font(.system(size: max(9, 15 * s), weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(16 * s)
            }
            .overlay(alignment: .bottomLeading) {
                Text(Self.kind(of: item, gridSize: gridSize))
                    .font(.system(size: max(8, 12 * s)))
                    .lineLimit(1)
                    .opacity(0.8)
                    .padding(16 * s)
            }
            .foregroundStyle(.white)
    }
}
