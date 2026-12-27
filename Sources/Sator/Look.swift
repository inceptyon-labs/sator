import LayoutEngine
import SwiftUI

/// What's behind the pages: the device's own wallpaper, spread out until only its colors are left.
struct Stage: View {
    let ambient: NSImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        Color(nsColor: dark ? .underPageBackgroundColor : .windowBackgroundColor)
            .overlay {
                if let ambient {
                    Image(nsImage: ambient)
                        .resizable()
                        .interpolation(.high)
                        .opacity(dark ? 0.55 : 0.5)
                        // Fainter at the top, under the words there.
                        .mask(LinearGradient(colors: [.black.opacity(0.35), .black], startPoint: .top, endPoint: .center))
                }
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// The phone or iPad around a page: its metal edge, the buttons, the black border and the Dynamic
/// Island. It's drawn outside the page's own bounds, so drops on the page keep their coordinates.
struct DeviceBody: ViewModifier {
    let geometry: ScreenGeometry
    let scale: Double

    /// How far the body reaches past the screen, in points on this Mac's screen.
    static func border(_ geometry: ScreenGeometry, _ scale: Double) -> Double {
        geometry.width * scale * (geometry.isPad ? 0.046 : 0.034)
    }

    /// The scale at which a device, body included, is `height` tall.
    static func scale(toFit height: Double, _ geometry: ScreenGeometry) -> Double {
        min(0.8, max(0.3, height / (geometry.height + 2 * border(geometry, 1))))
    }

    func body(content: Content) -> some View {
        let border = Self.border(geometry, scale)
        let edge = max(1.5, border * (geometry.isPad ? 0.12 : 0.3))
        let radius = geometry.cornerRadius * scale
        content
            .overlay(alignment: .top) {
                if geometry.hasIsland {
                    Capsule()
                        .fill(.black)
                        .frame(width: geometry.width * scale * 0.28, height: geometry.width * scale * 0.083)
                        .offset(y: geometry.width * scale * 0.032)
                        .allowsHitTesting(false)
                }
            }
            .background {
                ZStack {
                    if !geometry.isPad { buttons(border: border) }
                    RoundedRectangle(cornerRadius: radius + border, style: .continuous)
                        .fill(LinearGradient(colors: [Color(white: 0.62), Color(white: 0.34), Color(white: 0.5)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .padding(-border)
                        .shadow(color: .black.opacity(0.3), radius: 18 * scale + 6, y: 14 * scale + 4)
                    RoundedRectangle(cornerRadius: radius + border - edge, style: .continuous)
                        .fill(.black)
                        .padding(edge - border)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .padding(border)
    }

    /// Action and volume on the left, the side button on the right.
    private func buttons(border: Double) -> some View {
        let height = geometry.height * scale
        let thickness = max(2, border * 0.32)
        func button(_ y: Double, _ length: Double, left: Bool) -> some View {
            RoundedRectangle(cornerRadius: thickness / 2, style: .continuous)
                .fill(Color(white: 0.42))
                .frame(width: thickness * 2, height: height * length)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: left ? .topLeading : .topTrailing)
                .offset(x: (border + thickness) * (left ? -1 : 1), y: height * y)
        }
        return ZStack {
            button(0.165, 0.035, left: true)
            button(0.225, 0.065, left: true)
            button(0.305, 0.065, left: true)
            button(0.245, 0.105, left: false)
        }
    }
}

/// How a change is shown wherever it's drawn: one color and symbol per kind.
struct ChangeMark: Hashable {
    let color: Color
    let symbol: String

    static let added = ChangeMark(color: .green, symbol: "plus")
    static let removed = ChangeMark(color: .red, symbol: "minus")
    static let moved = ChangeMark(color: .blue, symbol: "arrow.right")
    static let resized = ChangeMark(color: .orange, symbol: "arrow.up.left.and.arrow.down.right")
    static let renamed = ChangeMark(color: .purple, symbol: "pencil")

    init(color: Color, symbol: String) {
        self.color = color
        self.symbol = symbol
    }

    init(_ kind: LayoutDiff.Change.Kind) {
        self = switch kind {
        case .added: .added
        case .removed: .removed
        case .moved: .moved
        case .resized: .resized
        case .renamed: .renamed
        }
    }
}

/// A change's symbol on a dot of its color, on the corner of what changed.
struct ChangeBadge: View {
    let mark: ChangeMark
    let size: Double

    var body: some View {
        Image(systemName: mark.symbol)
            .font(.system(size: size * 0.55, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(mark.color, in: .circle)
            .accessibilityHidden(true)
    }
}

extension LayoutDiff {
    /// The items to mark, by identity: in the new layout, or in the old one for `removed`.
    /// An app that's in a folder marks the folder.
    func marks(removed: Bool = false) -> [String: ChangeMark] {
        var marks: [String: ChangeMark] = [:]
        for change in changes {
            let isRemoved = if case .removed = change.kind { true } else { false }
            guard isRemoved == removed else { continue }
            let id = change.place.folder.map { "folder:\($0)" } ?? change.identity
            if change.place.folder == nil || marks[id] == nil { marks[id] = ChangeMark(change.kind) }
        }
        return marks
    }
}

/// One page of a layout as tiles, for a picture a few points wide: the page that changed most,
/// with what changed on it lit, as the letters are in Sator's icon.
struct Fingerprint: Hashable {
    struct Tile: Hashable {
        let cell: Cell
        let span: Span
        let mark: ChangeMark?
    }

    let isPad: Bool
    let columns: Int
    let rows: Int
    let tiles: [Tile]
    let dock: [ChangeMark?]

    /// `previous`: the layout before, whose page is shown when all that changed is that things left it.
    init(_ layout: LayoutEngine.Layout, previous: LayoutEngine.Layout?, diff: LayoutDiff?, metrics: HomeScreenMetrics) {
        var layout = layout
        var marks = diff?.marks() ?? [:]
        if marks.isEmpty, let previous, let removed = diff?.marks(removed: true), !removed.isEmpty {
            layout = previous
            marks = removed
        }
        let counts = layout.pages.map { page in page.count { marks[$0.identity] != nil } }
        let page = counts.max().flatMap { counts.firstIndex(of: $0) }.map { layout.pages[$0] } ?? []
        let spans = page.map { $0.span(on: metrics) }
        isPad = metrics.isPad
        columns = metrics.columns
        rows = metrics.rows
        tiles = zip(zip(page, spans), placeOnGrid(spans, columns: metrics.columns)).map { item, cell in
            Tile(cell: cell, span: item.1, mark: marks[item.0.identity])
        }
        dock = layout.dock.map { marks[$0.identity] }
    }
}

struct FingerprintView: View {
    let fingerprint: Fingerprint
    var height = 40.0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let f = fingerprint
        Canvas { context, size in
            let gap = size.height * 0.035
            let inset = size.height * 0.09
            // The grid's rows, then the dock.
            let side = min((size.width - 2 * inset - gap * Double(f.columns - 1)) / Double(f.columns),
                           (size.height - 2 * inset - gap * Double(f.rows + 1)) / Double(f.rows + 1))
            let left = (size.width - side * Double(f.columns) - gap * Double(f.columns - 1)) / 2
            func fill(_ rect: CGRect, _ mark: ChangeMark?) {
                context.fill(Path(roundedRect: rect, cornerRadius: side * 0.28, style: .continuous),
                             with: .color(mark?.color ?? .white.opacity(0.24)))
            }
            for tile in f.tiles where tile.cell.row + tile.span.rows <= f.rows {
                fill(CGRect(x: left + Double(tile.cell.column) * (side + gap), y: inset + Double(tile.cell.row) * (side + gap),
                            width: Double(tile.span.columns) * (side + gap) - gap,
                            height: Double(tile.span.rows) * (side + gap) - gap), tile.mark)
            }
            // An iPad's dock holds more than its grid is wide.
            let step = min(side + gap, (size.width - 2 * inset + gap) / Double(max(f.dock.count, 1)))
            let width = Double(f.dock.count) * step - gap
            for (index, mark) in f.dock.enumerated() {
                fill(CGRect(x: (size.width - width) / 2 + Double(index) * step, y: size.height - inset - side,
                            width: step - gap, height: side), mark)
            }
        }
        .frame(width: height * (f.isPad ? 0.75 : 0.62), height: height)
        // Dark in light mode too, like the icon and the phones.
        .background(Color(red: 0.07, green: 0.075, blue: 0.09), in: .rect(cornerRadius: height * (f.isPad ? 0.09 : 0.16), style: .continuous))
        .overlay {
            if colorScheme == .dark {
                RoundedRectangle(cornerRadius: height * (f.isPad ? 0.09 : 0.16), style: .continuous).strokeBorder(.white.opacity(0.18))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A symbol on an app-shaped tile, for headings.
struct SymbolTile: View {
    let symbol: String
    var color: Color = .accentColor
    var size = 28.0

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
            .fill(color.gradient)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A sheet's title beside its tile.
struct SheetTitle: View {
    let title: String
    let symbol: String
    var color: Color = .accentColor

    var body: some View {
        HStack(spacing: 10) {
            SymbolTile(symbol: symbol, color: color)
            Text(title).font(.title2.bold())
        }
    }
}

/// Whether a device is connected, as a dot beside the words.
struct StatusDot: View {
    let isOn: Bool

    var body: some View {
        Circle()
            .fill(isOn ? Color.green : Color.secondary.opacity(0.5))
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

/// Empty app-shaped places, as the phone leaves where an app will land.
struct EmptySlots: View {
    var count = 5
    var side = 40.0
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 12) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                    .strokeBorder(color.opacity(0.55 - Double(index) * 0.09), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: side, height: side)
            }
        }
        .accessibilityHidden(true)
    }
}

extension Summary {
    /// `words` with its numbers standing out.
    var styledWords: AttributedString {
        var text = AttributedString(words)
        text.foregroundColor = .secondary
        for run in words.matches(of: /\d+/) {
            guard let range = Range(run.range, in: text) else { continue }
            text[range].foregroundColor = .primary
            text[range].font = .body.weight(.semibold).monospacedDigit()
        }
        return text
    }
}
