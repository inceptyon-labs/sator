import AppKit
import LayoutEngine
import SwiftUI

/// The editor: pages side by side, the open folder over them, and Parking below.
struct EditorView: View {
    let model: AppModel
    @Bindable var draft: Draft
    @AppStorage("showsAppNames") private var showsAppNames = false
    /// Holds the keyboard focus so ⌫ reaches `onDeleteCommand` rather than the sidebar.
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let geometry = ScreenGeometry(metrics: draft.layout.metrics)
        VStack(spacing: 0) {
            header
            GeometryReader { proxy in
                let scale = DeviceBody.scale(toFit: proxy.size.height - 74, geometry)
                let context = context(geometry: geometry, scale: scale, names: showsAppNames)
                ScrollViewReader { scroller in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 28) {
                            ForEach(draft.layout.pages.indices, id: \.self) { page in
                                VStack(spacing: 8) {
                                    PageMenu(page: page, model: model, draft: draft)
                                    EditorPage(page: page, model: model, draft: draft, context: context)
                                        .modifier(DeviceBody(geometry: geometry, scale: scale))
                                }
                                .id(page)
                            }
                            NewPageTarget(model: model, draft: draft, radius: geometry.cornerRadius * scale * 0.7,
                                          size: CGSize(width: 110, height: geometry.height * scale))
                                .padding(.top, 34 + DeviceBody.border(geometry, scale))
                        }
                        .padding(20)
                    }
                    .onChange(of: draft.keyPage) { _, page in
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { scroller.scrollTo(page) }
                    }
                }
            }
            .overlay {
                if let folder = draft.openFolder, draft.layout.entry(folder)?.isFolder == true {
                    FolderOverlay(folderID: folder, model: model, draft: draft,
                                  context: context(geometry: geometry, scale: 0.75))
                        .id(folder)
                }
            }
            HStack(spacing: 12) {
                ParkingShelf(model: model, draft: draft, context: context(geometry: geometry, scale: Self.shelfScale))
                DeleteShelf(model: model, draft: draft, context: context(geometry: geometry, scale: Self.shelfScale))
                    .frame(width: draft.layout.toDelete.isEmpty ? 260 : 340)
            }
            .frame(height: shelfHeight(geometry))
            .padding([.horizontal, .bottom], 12)
        }
        .background { Stage(ambient: model.assets.ambients[draft.udid]) }
        // The hint going, a message, and Parking filling or emptying resize the pages: ease it.
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: Chrome(draft))
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onChange(of: draft.selection) {
            // Not while a folder is open: its name field has the focus.
            if draft.openFolder == nil { focused = true }
        }
        .onDeleteCommand { model.park(draft.orderedSelection, draft: draft) }
        // The editor has the focus, so Escape for an open folder arrives here, not at the overlay.
        .onExitCommand { draft.open(folder: nil) }
        // ⌥-arrows are Layout ▸ Move Selection.
        .onMoveCommand(perform: step)
        .onKeyPress(.space, action: selectAtCursor)
        .onKeyPress(.return, action: openSelectedFolder)
        // Edit ▸ Select All: everything on the page in use.
        .onCommand(#selector(NSText.selectAll(_:))) {
            let page = draft.keyPage
            guard draft.openFolder == nil, draft.layout.pages.indices.contains(page) else { return }
            draft.selection = Set(draft.layout.pages[page].entries.map(\.id))
            draft.cursor = draft.layout.pages[page].entries.last?.id
        }
    }

    private func selectAtCursor() -> KeyPress.Result {
        guard draft.openFolder == nil, let id = draft.cursor ?? draft.orderedSelection.last else { return .ignored }
        draft.select(id, extending: true)
        draft.showsCursor = true
        return .handled
    }

    private func openSelectedFolder() -> KeyPress.Result {
        guard draft.openFolder == nil, draft.selection.count == 1, let id = draft.selection.first,
              draft.layout.entry(id)?.isFolder == true else { return .ignored }
        draft.open(folder: id)
        return .handled
    }

    /// As tall as what's on the shelves. Empty ones are only places to drop, so the pages get their room.
    private func shelfHeight(_ geometry: ScreenGeometry) -> Double {
        let layout = draft.layout
        guard !layout.parked.isEmpty || !layout.toDelete.isEmpty else { return 72 }
        let widgetRows = layout.parked.filter(\.isWidget).map { ParkingShelf.cells($0, geometry.metrics).height }.max() ?? 0
        let icon = geometry.icon * Self.shelfScale
        // Around the icons: the title, their names, and the spacing. To Delete says more, on two lines.
        return max(icon, widgetRows * icon * ParkingShelf.widgetScale) + 94
            + (layout.toDelete.isEmpty ? 0 : 14) + (showsUse ? 30 : 0)
    }

    private static let shelfScale = 0.6

    /// Whether apps in To Delete have a line under them saying how much they're used.
    private var showsUse: Bool {
        draft.layout.toDelete.contains { $0.appID.map { draft.useNotes[$0] != nil } ?? false }
    }

    /// Arrow keys: the next item that way, across to the next page at the sides, and between the
    /// bottom row and the dock. Shift adds to the selection.
    private func step(_ direction: MoveCommandDirection) {
        guard draft.openFolder == nil else { return }
        let layout = draft.layout
        guard let from = draft.cursor.flatMap({ layout.entry($0) == nil ? nil : $0 }) ?? draft.orderedSelection.last else {
            if let first = layout.pages.indices.contains(draft.keyPage) ? layout.pages[draft.keyPage].entries.first : nil {
                go(to: first.id, page: draft.keyPage, extending: false)
            }
            return
        }
        guard let (id, page) = draft.neighbor(of: from, direction, page: draft.keyPage) else { return }
        go(to: id, page: page, extending: NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
    }

    private func go(to id: Int, page: Int?, extending: Bool) {
        if extending { draft.selection.insert(id) } else { draft.selection = [id] }
        draft.cursor = id
        draft.showsCursor = true
        if let page { draft.keyPage = page }
    }

    @ViewBuilder private var header: some View {
        // The instructions go once the first edit shows they're known. Changes kept over a quit
        // say so instead, until the next edit.
        let hint = draft.canUndo ? nil
            : draft.keptAt.map { "These are the changes you kept when Sator quit on \($0.formatted(date: .abbreviated, time: .shortened)). They haven't been applied." }
            ?? "Drag an app onto another to make a folder, or between two to move it there. \(draft.layout.metrics.isPad ? "" : "Drop on an empty spot to leave a gap. ")⌘-click to select more."
        // A refused drop's message shows on its page instead.
        let message = draft.messagePage == nil ? draft.message : nil
        if hint != nil || message != nil || draft.busy != nil {
            HStack(alignment: .firstTextBaseline) {
                if let hint {
                    Label(hint, systemImage: draft.keptAt == nil ? "hand.draw" : "tray.full").foregroundStyle(.secondary)
                }
                Spacer()
                if let busy = draft.busy {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(busy).foregroundStyle(.secondary)
                    }
                }
                if let message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
    }

    /// `names`: app names under icons on the pages. Parking and folders show them anyway.
    private func context(geometry: ScreenGeometry, scale: Double, names: Bool = false) -> RenderContext {
        RenderContext(
            layout: draft.base, appNames: model.appNames(draft), geometry: geometry, scale: scale,
            wallpaper: model.assets.wallpapers[draft.udid],
            source: IconSource(assets: model.assets, udid: draft.udid, fetches: model.isConnected(draft.udid),
                               epoch: model.assets.epochs[draft.udid] ?? 0),
            showsNames: names)
    }
}

/// What sizes the editor's header and Parking.
private struct Chrome: Equatable {
    let hint: Bool
    let message: String?
    let busy: String?
    let parked: Bool
    let toDelete: Bool

    @MainActor init(_ draft: Draft) {
        hint = !draft.canUndo
        message = draft.messagePage == nil ? draft.message : nil
        busy = draft.busy
        parked = !draft.layout.parked.isEmpty
        toDelete = !draft.layout.toDelete.isEmpty
    }
}

/// Drop here to put things on a new last page.
private struct NewPageTarget: View {
    let model: AppModel
    let draft: Draft
    let radius: Double
    let size: CGSize
    @State private var targeted = false
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(targeted ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.primary.opacity(hovering ? 0.08 : 0.03)))
            .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "plus").font(.title2.weight(.medium))
                    Text("New Page").font(.callout)
                }
                .foregroundStyle(.secondary)
            }
            .onHover { hovering = $0 }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture { draft.edit { try $0.addPage(at: draft.layout.pages.count) } }
            .dropDestination(for: String.self) { strings, _ in
                model.drop(strings, on: draft, at: .newPage(draft.layout.pages.count))
            } isTargeted: { targeted = $0 }
            .help("Click to add an empty page, or drop items here to put them on a new one.")
    }
}
