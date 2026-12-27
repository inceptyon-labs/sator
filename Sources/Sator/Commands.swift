import AppKit
import LayoutEngine
import SwiftUI

extension FocusedValues {
    /// Set by text fields while they're being typed in, so Undo stays on for the typing.
    @Entry var isTyping: Bool?
}

/// The menu bar while the window is open: files, undo for the draft, and the layout's actions
/// with their shortcuts.
struct SatorCommands: Commands {
    let model: AppModel
    let updater: Updater
    @AppStorage("showsAppNames") private var showsAppNames = false
    @FocusedValue(\.isTyping) private var isTyping
    /// Focused values don't reach the menu from a sheet, so one with a text field counts while it's up.
    private var canType: Bool {
        isTyping == true || model.smartArrange != nil || model.smartFolders != nil
            || (model.applying != nil && !model.license.unlocksApply)
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("Import…") { model.importLayout() }
                .keyboardShortcut("o")
                .disabled(model.draft != nil)
            Button("Export…") { if let snapshot = model.selectedSnapshot { model.export(snapshot) } }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.draft != nil || model.selectedSnapshot == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            // Text fields keep their own undo when there's no draft, and while their typing can be undone.
            Button("Undo") {
                if let draft = model.draft, !Self.typing({ $0.canUndo }) {
                    draft.undo()
                } else {
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                }
            }
            .keyboardShortcut("z")
            .disabled(!canType && model.draft?.canUndo == false)
            Button("Redo") {
                if let draft = model.draft, !Self.typing({ $0.canRedo }) {
                    draft.redo()
                } else {
                    NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
                }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!canType && model.draft?.canRedo == false)
        }
        CommandGroup(after: .sidebar) {
            // Not SidebarCommands: it lost track of the sidebar once editing hid and showed it.
            Button(model.showsSidebar ? "Hide Sidebar" : "Show Sidebar") {
                withAnimation { model.showsSidebar.toggle() }
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(model.draft != nil)
            // Named for what the panel shows, as the toolbar names it.
            let panel = model.draft == nil ? "Changes" : "App Library"
            Button(model.showsInspector ? "Hide \(panel)" : "Show \(panel)") { model.showsInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.control, .command])
            Toggle("Show App Names", isOn: $showsAppNames)
                .keyboardShortcut("n", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .help) {
            Button("Sator Help") { model.showsHelp = true }
                .keyboardShortcut("?", modifiers: .command)
        }
        CommandMenu("Layout") {
            if let draft = model.draft { editing(draft) } else { browsing }
        }
    }

    /// The Layout menu while a layout is edited.
    @ViewBuilder private func editing(_ draft: Draft) -> some View {
        Button("New Folder") { model.makeFolder(from: draft.orderedSelection, draft: draft) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(draft.selection.isEmpty)
        Button("Move to Parking") {
            // ⌘⌫ in a text field (a folder's name, the App Library search) still clears the line.
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor {
                editor.deleteToBeginningOfLine(nil)
            } else {
                model.park(draft.orderedSelection, draft: draft)
            }
        }
        .keyboardShortcut(.delete)
            .disabled(draft.selection.isEmpty)
        Button("Move to App Library") { model.moveToLibrary(draft.orderedSelection, draft: draft) }
            .disabled(draft.selection.isEmpty)
        Button("Delete Apps") { model.deleteApps(draft.orderedSelection, draft: draft) }
            .disabled(draft.selection.isEmpty)
        MoveToPageMenu(ids: draft.orderedSelection, draft: draft)
            .disabled(draft.selection.isEmpty)
        MoveToFolderMenu(ids: draft.orderedSelection, draft: draft)
        MoveSelectionMenu(draft: draft)
        WidgetSizeMenu(ids: draft.orderedSelection, draft: draft)
        Divider()
        ArrangeEveryPage(model: model, draft: draft)
        Divider()
        Button("Review Changes…") { model.reviewDraft() }
            .keyboardShortcut(.return)
            .disabled(!model.canReview(draft))
        Button("Discard Changes…") { model.requestDiscard() }
    }

    /// The Layout menu while the history is browsed.
    @ViewBuilder private var browsing: some View {
        let snapshot = model.selectedSnapshot
        Button("Read Now") { if let snapshot { model.read(snapshot.udid) } }
            .keyboardShortcut("r")
            .disabled(snapshot.map { !model.isConnected($0.udid) || model.isReading($0.udid) } ?? true)
        Button("Edit Layout") { if let snapshot { model.startEditing(snapshot) } }
            .keyboardShortcut("e")
            .disabled(snapshot.map { !model.canEdit($0) } ?? true)
        Button("Restore…") { if let snapshot { model.reviewRestore(snapshot) } }
            .disabled(snapshot.map { !model.canRestore($0) } ?? true)
    }
}

extension SatorCommands {
    /// Whether a text field is being typed in, and its undo manager says yes.
    @MainActor static func typing(_ can: (UndoManager) -> Bool) -> Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor,
              let undo = editor.undoManager else { return false }
        return can(undo)
    }
}

/// The size of one widget. Shows nothing for other items. The layout doesn't say which sizes a
/// widget comes in, so all of them are offered.
struct WidgetSizeMenu: View {
    let ids: [Int]
    let draft: Draft

    var body: some View {
        if ids.count == 1, let id = ids.first, let size = draft.layout.entry(id)?.resizableSize {
            Picker("Widget Size", selection: Binding { size } set: { new in draft.edit { try $0.resize(widget: id, to: new) } }) {
                ForEach(Item.widgetSizes, id: \.self) { Text($0.capitalized).tag($0) }
            }
            .pickerStyle(.menu)
        }
    }
}

/// Moves items to the end of a page, or onto a new last page.
struct MoveToPageMenu: View {
    let ids: [Int]
    let draft: Draft

    var body: some View {
        // The page everything is on already, if they share one: moving there does nothing.
        let pages = Set(ids.map { id -> Int? in
            if case .page(let page, _)? = draft.layout.spot(of: id) { page } else { nil }
        })
        let current = pages.count == 1 ? pages.first ?? nil : nil
        Menu("Move to Page") {
            ForEach(draft.layout.pages.indices, id: \.self) { page in
                Button("Page \(page + 1)") { draft.edit { try $0.move(ids, to: .end(.page(page))) } }
                    .disabled(page == current)
            }
            Divider()
            Button("New Page") { draft.edit { try $0.move(ids, to: .newPage(draft.layout.pages.count)) } }
        }
    }
}

/// What arranges the whole Home Screen, in the Arrange and Layout menus.
struct ArrangeEveryPage: View {
    let model: AppModel
    let draft: Draft

    var body: some View {
        let pages = Array(draft.layout.pages.indices)
        let folders = model.folders(on: pages, draft: draft)
        Button("Arrange with Apple Intelligence…") { model.smartArrange = SmartArrange() }
            .disabled(draft.busy != nil)
        Divider()
        Menu("Sort Every Page") {
            SortButtons(model: model, draft: draft, containers: pages.map { .page($0) })
        }
        .disabled(draft.busy != nil)
        Menu("Sort All Pages as One") {
            SortButtons(model: model, draft: draft, acrossPages: true)
        }
        .disabled(draft.busy != nil)
        Button("Fill Pages from the Start") { model.fillFromStart(draft: draft) }
        Divider()
        Button("Make Folders by Category on Every Page") {
            Task { await model.makeCategoryFolders(pages: pages, draft: draft) }
        }
        .disabled(draft.busy != nil)
        Button("Make Folders with Apple Intelligence…") { model.smartFolders = SmartFolders(pages: pages) }
            .disabled(draft.busy != nil)
        Button("Take Apps Out of Every Folder") { model.takeApart(folders, draft: draft) }
            .disabled(folders.isEmpty)
        Divider()
        Button("Move Offloaded Apps to App Library") { model.moveOffloadedToLibrary(draft: draft) }
        Button("Keep Only Page 1") { model.keepFirstPageOnly(draft: draft) }
            .disabled(pages.count < 2)
    }
}

/// ⌥-arrows: the selection one spot that way. In a text field they move the caret, as there.
private struct MoveSelectionMenu: View {
    let draft: Draft

    var body: some View {
        Menu("Move Selection") {
            item("Left", .left, .leftArrow, #selector(NSResponder.moveWordLeft(_:)))
            item("Right", .right, .rightArrow, #selector(NSResponder.moveWordRight(_:)))
            item("Up", .up, .upArrow, #selector(NSResponder.moveToBeginningOfParagraph(_:)))
            item("Down", .down, .downArrow, #selector(NSResponder.moveToEndOfParagraph(_:)))
        }
    }

    private func item(_ title: String, _ direction: MoveCommandDirection, _ key: KeyEquivalent,
                      _ caretMove: Selector) -> some View {
        Button(title) {
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor {
                editor.doCommand(by: caretMove)
            } else {
                draft.nudge(direction)
            }
        }
        .keyboardShortcut(key, modifiers: .option)
        .disabled(draft.selection.isEmpty || draft.openFolder != nil)
    }
}

/// Moves apps and web clips into a folder on the pages or in the dock.
struct MoveToFolderMenu: View {
    let ids: [Int]
    let draft: Draft

    var body: some View {
        let layout = draft.layout
        let folders = layout.namedFolders
        let movable = !ids.isEmpty && ids.allSatisfy { layout.entry($0)?.isIcon == true }
        Menu("Move into Folder") {
            ForEach(folders, id: \.entry.id) { folder in
                Button(folder.title) {
                    draft.edit { try $0.move(ids, to: .end(.folder(folder.entry.id, page: nil))) }
                }
                // Already in it.
                .disabled(ids.allSatisfy {
                    if case .folder(folder.entry.id, _, _)? = layout.spot(of: $0) { true } else { false }
                })
            }
        }
        .disabled(!movable || folders.isEmpty)
    }
}

/// Puts an App Library app on a page, in a folder or in the dock, without dragging it.
struct AddFromLibraryMenu: View {
    let bundleID: String
    let model: AppModel
    let draft: Draft

    var body: some View {
        let folders = draft.layout.namedFolders
        Menu("Add to Page") {
            ForEach(draft.layout.pages.indices, id: \.self) { page in
                Button("Page \(page + 1)") { add(to: .end(.page(page))) }
            }
            Divider()
            Button("New Page") { add(to: .newPage(draft.layout.pages.count)) }
        }
        Menu("Add to Folder") {
            ForEach(folders, id: \.entry.id) { folder in
                Button(folder.title) { add(to: .end(.folder(folder.entry.id, page: nil))) }
            }
        }
        .disabled(folders.isEmpty)
        Button("Add to Dock") { add(to: .end(.dock)) }
    }

    private func add(to target: EditableLayout.Target) {
        let items = model.libraryItems([bundleID], draft: draft)
        draft.edit { try $0.add(items, to: target) }
    }
}

private extension EditableLayout {
    /// The folders on the pages and in the dock, with a title that says where each one is.
    var namedFolders: [(entry: Entry, title: String)] {
        func titled(_ entries: [Entry], _ place: String) -> [(entry: Entry, title: String)] {
            entries.filter(\.isFolder).map { ($0, "\($0.item.displayName ?? "Folder") (\(place))") }
        }
        return pages.enumerated().flatMap { titled($1.entries, "Page \($0 + 1)") } + titled(dock, "Dock")
    }
}
