import LayoutEngine
import SwiftUI

/// A page's title and its menu. Drag the title onto another page's to move the page there.
struct PageMenu: View {
    let page: Int
    let model: AppModel
    let draft: Draft
    @State private var targeted = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .padding(4)
                .contentShape(Rectangle())
                .draggable(draft.dragPayload(page: page)) {
                    Label("Page \(page + 1)", systemImage: "rectangle.portrait")
                }
                .help("Drag onto another page's title to move this page there")
            menu
        }
        .padding(.horizontal, 8)
        .background(Capsule().fill(Color.accentColor.opacity(targeted ? 0.3 : 0)))
        .background(.regularMaterial, in: .capsule)
        .dropDestination(for: String.self) { strings, _ in
            guard case .page(let from)? = strings.lazy.compactMap(DragPayload.init).first else { return false }
            return draft.edit { $0.movePage(from, to: page) }
        } isTargeted: { targeted = $0 }
    }

    private var menu: some View {
        let count = draft.layout.pages.count
        return Menu {
            Section("Sort This Page") {
                SortButtons(model: model, draft: draft, containers: [.page(page)])
            }
            .disabled(draft.busy != nil)
            Button("Make Folders by Category") { Task { await model.makeCategoryFolders(pages: [page], draft: draft) } }
                .disabled(draft.busy != nil)
            Button("Make Folders with Apple Intelligence…") { model.smartFolders = SmartFolders(pages: [page]) }
                .disabled(draft.busy != nil)
            let folders = model.folders(on: [page], draft: draft)
            Button("Take Apps Out of Folders") { model.takeApart(folders, draft: draft) }
                .disabled(folders.isEmpty)
            Divider()
            Button("Move Page Left") { draft.edit { $0.movePage(page, to: page - 1) } }.disabled(page == 0)
            Button("Move Page Right") { draft.edit { $0.movePage(page, to: page + 1) } }.disabled(page == count - 1)
            Button("New Page Before") { draft.edit { try $0.addPage(at: page) } }
            Button("New Page After") { draft.edit { try $0.addPage(at: page + 1) } }
            Divider()
            Button("Delete Page", role: .destructive) { draft.edit { $0.removePage(page) } }
        } label: {
            Text("Page \(page + 1)").font(.callout.weight(.medium))
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        // A comfortable target, not just the words.
        .frame(minHeight: 26)
        .contentShape(Rectangle())
        .help("Sort, move or delete this page. Deleting a page puts its items in Parking.")
    }
}

/// Where a drop on a page lands, from the pointer, as on the phone: the middle of an item makes
/// a folder (or goes into one), its sides put the dragged items before or after it, and an
/// empty spot keeps them at that spot.
enum PageDrop: Equatable {
    case onto(Int)
    case before(Int)
    case after(Int)
    case cell(Cell)
    case dock
}

/// The drop under the pointer, kept apart so moving the pointer redraws only the marker.
@MainActor
@Observable
final class DropHover {
    var drop: PageDrop?
    /// Why that drop would be refused, such as the page being full.
    var refusal: String?
}

/// One page in the editor. Every item can be dragged; the page takes drops as a whole and
/// works out where from the pointer.
struct EditorPage: View {
    let page: Int
    let model: AppModel
    let draft: Draft
    let context: RenderContext
    @State private var hover = DropHover()

    var body: some View {
        let g = context.geometry
        let s = context.scale
        let layout = draft.layout
        let frames = frames(layout)
        ZStack(alignment: .topLeading) {
            Wallpaper(image: context.wallpaper, size: CGSize(width: g.width * s, height: g.height * s))
            ForEach(frames.page, id: \.entry.id) { placed in
                EditorItem(entry: placed.entry, size: placed.frame.size * s, model: model, draft: draft, context: context,
                           pinned: layout.page(page).pins[placed.entry.id] != nil, takesDrops: false)
                    .offset(x: placed.frame.minX * s, y: placed.frame.minY * s)
            }
            DockShelf(geometry: g, count: frames.dock.count, scale: s)
            ForEach(frames.dock, id: \.entry.id) { placed in
                EditorItem(entry: placed.entry, size: placed.frame.size * s, model: model, draft: draft,
                           context: context, inDock: true, takesDrops: false)
                    .offset(x: placed.frame.minX * s, y: placed.frame.minY * s)
            }
            DropMarker(hover: hover, frames: frames, geometry: g, scale: s)
        }
        .frame(width: g.width * s, height: g.height * s, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: g.cornerRadius * s, style: .continuous))
        .overlay(alignment: .top) {
            // Why a drop here would be refused, while the drag is over the page, and why one was.
            if let text = hover.refusal ?? (draft.messagePage == page ? draft.message : nil) {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .symbolRenderingMode(.multicolor)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.25), value: layout.page(page))
        .animation(.snappy(duration: 0.25), value: layout.dock)
        .contentShape(Rectangle())
        .onTapGesture { draft.selection = [] }
        .dropDestination(for: String.self) { strings, session in
            hover.drop = nil
            hover.refusal = nil
            guard let drop = locate(session.location, in: frames) else { return }
            let done = switch drop {
            case .onto(let id): model.drop(strings, on: draft, onto: id)
            case .before(let id): model.drop(strings, on: draft, at: .before(id))
            case .after(let id): model.drop(strings, on: draft, at: .after(id))
            case .cell(let cell): model.drop(strings, on: draft, at: .cell(page: page, cell))
            case .dock: model.drop(strings, on: draft, at: .end(.dock))
            }
            if !done, draft.message != nil { draft.messagePage = page }
        }
        .onDropSessionUpdated { session in
            let drop: PageDrop?
            switch session.phase {
            case .entering, .active: drop = locate(session.location, in: frames)
            default: drop = nil
            }
            guard hover.drop != drop else { return }
            hover.drop = drop
            hover.refusal = drop.flatMap(target).flatMap { model.refusal(of: draft.drag, at: $0, draft: draft) }
        }
    }

    /// Where a drop lands, for the drops that can be refused for want of room.
    private func target(_ drop: PageDrop) -> EditableLayout.Target? {
        switch drop {
        case .onto(let id): draft.layout.entry(id)?.isFolder == true ? .end(.folder(id, page: nil)) : nil
        case .before(let id): .before(id)
        case .after(let id): .after(id)
        case .cell(let cell): .cell(page: page, cell)
        case .dock: .end(.dock)
        }
    }

    struct Placed {
        let entry: EditableLayout.Entry
        /// In points on the device's screen.
        let frame: CGRect
        /// How far around it a drop still counts as on or next to it.
        let reach: Double

        var zone: CGRect { frame.insetBy(dx: -reach, dy: -reach) }
    }

    struct Frames {
        let page: [Placed]
        let dock: [Placed]
    }

    private func frames(_ layout: EditableLayout) -> Frames {
        let g = context.geometry
        let cells = layout.cells(of: page)
        let page = zip(layout.page(page).entries, cells).map { entry, cell in
            Placed(entry: entry, frame: g.frame(cell, entry.item.span(on: g.metrics), isWidget: entry.isWidget),
                   reach: g.reach(isWidget: entry.isWidget))
        }
        let dock = layout.dock.enumerated().map { index, entry in
            Placed(entry: entry, frame: g.dockFrame(index, of: layout.dock.count), reach: g.dockReach(of: layout.dock.count))
        }
        return Frames(page: page, dock: dock)
    }

    private func locate(_ location: CGPoint, in frames: Frames) -> PageDrop? {
        let g = context.geometry
        let point = CGPoint(x: location.x / context.scale, y: location.y / context.scale)
        let pad = g.reach()
        func zone(_ placed: Placed) -> PageDrop {
            let fraction = (point.x - placed.frame.minX) / placed.frame.width
            if placed.entry.isWidget { return fraction < 0.5 ? .before(placed.entry.id) : .after(placed.entry.id) }
            return fraction < 0.25 ? .before(placed.entry.id) : fraction > 0.75 ? .after(placed.entry.id) : .onto(placed.entry.id)
        }
        if g.dock(of: frames.dock.count).contains(point) {
            return frames.dock.first { $0.zone.contains(point) }.map(zone) ?? .dock
        }
        if let placed = frames.page.first(where: { $0.zone.contains(point) }) {
            return zone(placed)
        }
        let column = Int(((point.x - g.inset + pad) / g.pitch).rounded(.down))
        let row = Int(((point.y - g.top + pad) / g.pitch).rounded(.down))
        guard (0..<g.metrics.columns).contains(column), (0..<g.metrics.rows).contains(row) else { return nil }
        return .cell(Cell(column: column, row: row))
    }
}

/// Shows where a drop would land: a ring for a new folder, a bar between items, or the spot.
private struct DropMarker: View {
    let hover: DropHover
    let frames: EditorPage.Frames
    let geometry: ScreenGeometry
    let scale: Double

    var body: some View {
        let s = scale
        let g = geometry
        let all = frames.page + frames.dock
        // A drop that would be refused shows no place to land.
        switch hover.refusal == nil ? hover.drop : nil {
        case .onto(let id):
            if let frame = all.first(where: { $0.entry.id == id })?.frame {
                let pad = g.icon * 0.15
                RoundedRectangle(cornerRadius: frame.width * 0.3 * s, style: .continuous)
                    .fill(Color.white.opacity(0.25))
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: (frame.width + pad) * s, height: (frame.height + pad) * s)
                    .offset(x: (frame.minX - pad / 2) * s, y: (frame.minY - pad / 2) * s)
                    .allowsHitTesting(false)
            }
        case .before(let id), .after(let id):
            if let placed = all.first(where: { $0.entry.id == id }) {
                let frame = placed.frame
                let x = if case .before = hover.drop { placed.zone.minX } else { placed.zone.maxX }
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: g.icon * s)
                    .offset(x: x * s - 2, y: frame.minY * s + (frame.height - g.icon) * s / 2)
                    .allowsHitTesting(false)
            }
        case .cell(let cell):
            let frame = g.frame(cell, Span(columns: 1, rows: 1))
            RoundedRectangle(cornerRadius: g.icon * 0.225 * s, style: .continuous)
                .fill(Color.accentColor.opacity(0.35))
                .frame(width: g.icon * s, height: g.icon * s)
                .offset(x: frame.minX * s, y: frame.minY * s)
                .allowsHitTesting(false)
        case .dock:
            let dock = g.dock(of: frames.dock.count)
            RoundedRectangle(cornerRadius: dock.height * 0.33 * s, style: .continuous)
                .fill(Color.accentColor.opacity(0.3))
                .frame(width: dock.width * s, height: dock.height * s)
                .offset(x: dock.minX * s, y: dock.minY * s)
                .allowsHitTesting(false)
        case nil:
            EmptyView()
        }
    }
}
