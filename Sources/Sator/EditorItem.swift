import AppKit
import LayoutEngine
import SwiftUI

/// An item in the editor: click to select, drag to move. In Parking and folders, drop onto it
/// to put things in front of it (or, for a folder, into it; hold Option to put them in front
/// of the folder). Pages take drops themselves.
struct EditorItem: View {
    let entry: EditableLayout.Entry
    let size: CGSize
    let model: AppModel
    let draft: Draft
    let context: RenderContext
    var pinned = false
    var inDock = false
    var showsTitle = false
    /// A line under the title.
    var note: String?
    var takesDrops = true
    @State private var targeted = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 4) {
            marked
                // Lifts a little under the pointer: it can be picked up.
                .scaleEffect(hovering && !entry.isWidget && !reduceMotion ? 1.06 : 1)
                .animation(.snappy(duration: 0.15), value: hovering)
                .onHover { hovering = $0 }
            if showsTitle {
                Text(context.title(entry.written)).font(.caption2).lineLimit(1).frame(width: size.width + 16)
            }
            if let note {
                Text(note).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(width: size.width + 24)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if entry.isFolder { draft.open(folder: entry.id) }
        })
        .onTapGesture { draft.select(entry.id, extending: NSEvent.modifierFlags.contains(.command)) }
        .draggable(draft.dragPayload(entry.id))
        .modifier(ItemDrop(enabled: takesDrops, targeted: $targeted) { strings in
            let target: EditableLayout.Target = entry.isFolder && !NSEvent.modifierFlags.contains(.option)
                ? .end(.folder(entry.id, page: nil)) : .before(entry.id)
            return model.drop(strings, on: draft, at: target)
        })
        .contextMenu { EntryMenu(entry: entry, model: model, draft: draft, pinned: pinned) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenName)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { draft.select(entry.id, extending: false) }
        .accessibilityActions {
            Button("Add to Selection") { draft.select(entry.id, extending: true) }
            if entry.isFolder {
                Button("Open Folder") { draft.open(folder: entry.id) }
            }
            // Apps in an open folder move by dragging.
            if draft.openFolder == nil {
                Button("Move Left") { nudge(.left) }
                Button("Move Right") { nudge(.right) }
                Button("Move Up") { nudge(.up) }
                Button("Move Down") { nudge(.down) }
            }
            Button("Move to Parking") { model.park(draft.dragged(entry.id), draft: draft) }
        }
    }

    private var selected: Bool { draft.selection.contains(entry.id) }

    /// The item with what's drawn on it: a drop, the selection, the arrow keys' place, and the pin.
    private var marked: some View {
        let radius = entry.isWidget ? context.geometry.widgetRadius * context.scale : size.width * 0.225
        // Holding Option over a folder puts the drop in front of it, not in it.
        let inFront = targeted && entry.isFolder && NSEvent.modifierFlags.contains(.option)
        return ItemView(item: entry.written, size: size, context: context, inDock: inDock, interactive: false)
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.accentColor.opacity(targeted && !inFront ? 0.35 : 0))
            }
            .overlay(alignment: .leading) {
                if inFront {
                    Capsule().fill(Color.accentColor).frame(width: 4, height: size.height).offset(x: -7)
                }
            }
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(-3)
                }
            }
            .overlay {
                // Where the arrow keys are, selected or not.
                if draft.showsCursor && draft.cursor == entry.id {
                    RoundedRectangle(cornerRadius: radius + 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                        .padding(-7)
                }
            }
            .overlay(alignment: .topTrailing) {
                if pinned {
                    Image(systemName: "pin.circle.fill")
                        .font(.system(size: max(12, size.width * 0.28)))
                        .foregroundStyle(.white, Color.accentColor)
                        .offset(x: size.width * 0.12, y: -size.width * 0.12)
                        .help("Stays at this spot, leaving a gap")
                }
            }
    }

    /// Moves this item, or the selection it's in, one spot. Folders are in the context menu.
    private func nudge(_ direction: MoveCommandDirection) {
        if !draft.selection.contains(entry.id) { draft.select(entry.id, extending: false) }
        if case .page(let p, _)? = draft.layout.spot(of: entry.id) { draft.keyPage = p }
        draft.nudge(direction)
    }

    /// What VoiceOver says: the name, and what kind of item when it isn't an app.
    private var spokenName: String {
        var words = [context.title(entry.written)]
        if entry.isFolder { words.append("folder, \(entry.contents.count) \(entry.contents.count == 1 ? "app" : "apps")") }
        if entry.isWidget { words.append("widget") }
        if case .offloadedApp = entry.item.kind { words.append("offloaded") }
        if pinned { words.append("set apart") }
        if let note { words.append(note) }
        return words.joined(separator: ", ")
    }
}

private struct ItemDrop: ViewModifier {
    let enabled: Bool
    @Binding var targeted: Bool
    let drop: ([String]) -> Bool

    func body(content: Content) -> some View {
        if enabled {
            content.dropDestination(for: String.self) { strings, _ in drop(strings) } isTargeted: { targeted = $0 }
        } else {
            content
        }
    }
}

/// The menu of an item, acting on the selection when the item is in it.
private struct EntryMenu: View {
    let entry: EditableLayout.Entry
    let model: AppModel
    let draft: Draft
    let pinned: Bool

    var body: some View {
        let ids = draft.dragged(entry.id)
        let entries = ids.compactMap(draft.layout.entry)
        if entries.allSatisfy(\.isIcon) {
            Button(ids.count > 1 ? "New Folder from \(ids.count) Items" : "New Folder") { model.makeFolder(from: ids, draft: draft) }
        }
        if entry.isFolder {
            Button("Open Folder") { draft.open(folder: entry.id) }
            let folders = entries.filter(\.isFolder).map(\.id)
            Button(folders.count > 1 ? "Take \(folders.count) Folders Apart" : "Take Folder Apart") {
                model.takeApart(folders, draft: draft)
            }
        }
        if pinned {
            Button("Put Back in Line") { draft.edit { $0.unpin(entry.id) } }
        }
        WidgetSizeMenu(ids: ids, draft: draft)
        Divider()
        MoveToPageMenu(ids: ids, draft: draft)
        MoveToFolderMenu(ids: ids, draft: draft)
        Button("Move to Parking") { model.park(ids, draft: draft) }
        if entries.allSatisfy({ $0.appID != nil || $0.isFolder }) {
            Button("Move to App Library") { model.moveToLibrary(ids, draft: draft) }
            deleteApps(ids, entries)
        }
        if entries.allSatisfy({ $0.appID == nil && !$0.isFolder }) {
            Button(ids.count > 1 ? "Delete \(ids.count) Items" : "Delete", role: .destructive) {
                draft.edit { $0.remove(ids) }
            }
        }
    }

    @ViewBuilder private func deleteApps(_ ids: [Int], _ entries: [EditableLayout.Entry]) -> some View {
        let apps = entries.flatMap { $0.isFolder ? $0.contents : [$0] }
        let deleting = Set(draft.layout.toDelete.map(\.id))
        if !apps.isEmpty, apps.allSatisfy(\.isDeletable), !ids.allSatisfy(deleting.contains) {
            Button(apps.count > 1 ? "Delete \(apps.count) Apps" : "Delete App", role: .destructive) {
                model.deleteApps(ids, draft: draft)
            }
        }
    }
}

/// By Name, By Color and By App Store Category, for the given pages, folder, dock or Parking,
/// or for every page as one run.
struct SortButtons: View {
    let model: AppModel
    let draft: Draft
    var containers: [EditableLayout.Container] = []
    var acrossPages = false

    var body: some View {
        Button("By Name") { sort(.name) }
        Button("By Color") { sort(.color) }
        Button("By App Store Category") { sort(.category) }
        Button("By Most Used") { sort(.usage) }
    }

    private func sort(_ order: ArrangeOrder) {
        Task {
            if acrossPages {
                await model.sortAcrossPages(by: order, draft: draft)
            } else {
                await model.arrange(containers, by: order, draft: draft)
            }
        }
    }
}
