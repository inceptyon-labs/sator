import Foundation
import LayoutEngine
import Testing
@testable import Sator

@MainActor
private func draft() -> Draft {
    let folder = Item(raw: ["displayName": .string("Tools"), "listType": .string("folder"),
                            "iconLists": .array([.array([app("Clock").value])])])
    return Draft(udid: udid, base: Layout(dock: [app("Phone")], pages: [[app("Maps"), app("Notes"), folder]]), baseDate: .now,
                 pins: [], metrics: .phone)
}

@MainActor
@Test func editsAreUndoneAndRedoneInOrder() throws {
    let draft = draft()
    let start = draft.layout
    #expect(!draft.hasChanges && !draft.canUndo && !draft.canRedo)

    #expect(draft.edit { try $0.move([id("Notes", in: draft)], to: .end(.dock)) })
    let moved = draft.layout
    #expect(draft.edit { try $0.addPage(at: 1) })
    let added = draft.layout
    #expect(draft.revision == 2)

    draft.undo()
    #expect(draft.layout == moved)
    draft.undo()
    #expect(draft.layout == start && !draft.hasChanges && !draft.canUndo)
    draft.undo()
    #expect(draft.layout == start)

    draft.redo()
    draft.redo()
    #expect(draft.layout == added && !draft.canRedo)
    // Work that waited can tell the layout changed, even back to how it was.
    #expect(draft.revision == 6)
}

@MainActor
@Test func aNewEditDropsWhatCouldBeRedone() {
    let draft = draft()
    draft.edit { try $0.addPage(at: 1) }
    draft.undo()
    #expect(draft.canRedo)
    draft.edit { $0.remove([id("Maps", in: draft)]) }
    #expect(!draft.canRedo)
}

@MainActor
@Test func aFailedEditChangesNothingAndSaysWhy() {
    let draft = draft()
    draft.edit { try $0.addPage(at: 1) }
    draft.undo()
    let before = draft.layout, revision = draft.revision
    let done = draft.edit { layout in
        layout.remove([id("Maps", in: draft)])
        throw EditError("There's no room.")
    }
    #expect(!done)
    #expect(draft.layout == before && draft.revision == revision)
    #expect(draft.message == "There's no room.")
    #expect(draft.canRedo && !draft.canUndo)
    // An edit that changes nothing is no step either.
    #expect(draft.edit { _ in })
    #expect(draft.message == nil && draft.canRedo && !draft.canUndo)
}

@MainActor
@Test func typingAFolderNameIsOneStep() {
    let draft = draft()
    let start = draft.layout
    let folder = id("Tools", in: draft)
    draft.open(folder: folder)
    for name in ["Tool", "Too", "Toons"] { draft.rename(folder: folder, to: name) }
    #expect(draft.layout.entry(folder)?.item.displayName == "Toons")
    draft.undo()
    #expect(draft.layout == start && !draft.canUndo)
    // Typed and then taken back, it leaves no step.
    draft.rename(folder: folder, to: "Tool")
    draft.rename(folder: folder, to: "Tools")
    #expect(draft.layout == start && !draft.canUndo)
}

@MainActor
@Test func useNotesStayWithTheAppsInToDelete() {
    let draft = draft()
    draft.edit(notes: ["com.example.Maps": "Opened 1× in 4 weeks", "com.example.Notes": "Not opened in 4 weeks"]) {
        try $0.move([id("Maps", in: draft)], to: .end(.toDelete))
    }
    #expect(draft.useNotes == ["com.example.Maps": "Opened 1× in 4 weeks"])
    #expect(draft.hasChanges)
    draft.undo()
    #expect(draft.useNotes.isEmpty)
    draft.redo()
    #expect(draft.useNotes.keys.sorted() == ["com.example.Maps"])
}
