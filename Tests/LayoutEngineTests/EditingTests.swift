import Foundation
import Testing
@testable import LayoutEngine

private func app(_ name: String) -> Item {
    Item(raw: [
        "bundleIdentifier": .string("com.example.\(name)"),
        "displayIdentifier": .string("com.example.\(name)"),
        "displayName": .string(name)
    ])
}

private func folder(_ name: String, _ apps: [Item]) -> Item {
    Item(raw: ["displayName": .string(name), "listType": .string("folder"), "iconLists": .array([.array(apps.map(\.value))])])
}

private func widget(_ size: String, extra: [String: PlistValue] = [:]) -> Item {
    Item(raw: [
        "displayIdentifier": .string(UUID().uuidString),
        "elementType": .string("widget"),
        "gridSize": .string(size),
        "widgetIdentifier": .string("com.example.widget")
    ].merging(extra) { $1 })
}

private func names(_ entries: [EditableLayout.Entry]) -> [String] {
    entries.map { $0.item.displayName ?? "?" }
}

private func id(_ layout: EditableLayout, _ name: String) -> Int {
    func find(_ entries: [EditableLayout.Entry]) -> Int? {
        for entry in entries {
            if entry.item.displayName == name { return entry.id }
            if let inner = find(entry.contents) { return inner }
        }
        return nil
    }
    return find(layout.dock + layout.pages.flatMap(\.entries) + layout.parked + layout.toDelete)!
}

@Test func anUneditedLayoutWritesBackAsRead() throws {
    let url = try #require(Bundle.module.url(forResource: "iphone-layout", withExtension: "plist", subdirectory: "Fixtures"))
    let layout = try Layout(iconState: Data(contentsOf: url))
    let output = EditableLayout(layout).output
    #expect(output.layout == layout)
    #expect(output.pins.flatMap(\.keys).isEmpty)
}

@Test func droppingOnAnItemPutsTheDraggedOnesInFront() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B"), app("C")], [app("D")]]))
    try layout.move([id(layout, "C"), id(layout, "D")], to: .before(id(layout, "A")))
    #expect(names(layout.pages[0].entries) == ["C", "D", "A", "B"])
    #expect(layout.pages[1].entries.isEmpty)
    // The empty page isn't written.
    #expect(layout.output.layout.pages.count == 1)
}

@Test func editsThatDontFitChangeNothing() throws {
    let full = (1...24).map { app("P\($0)") }
    var layout = EditableLayout(Layout(dock: (1...4).map { app("D\($0)") }, pages: [full, [app("X"), widget("small")]]))
    let before = layout

    #expect(throws: EditError("The dock holds 4 items. Move one out first.")) { try layout.move([id(layout, "X")], to: .end(.dock)) }
    #expect(throws: EditError("Page 1 is full. Drop it on another page, or on New Page.")) { try layout.move([id(layout, "X")], to: .before(id(layout, "P1"))) }
    let widgetID = layout.pages[1].entries[1].id
    #expect(throws: EditError("Widgets can't go in the dock.")) { try layout.move([widgetID], to: .before(id(layout, "D1"))) }
    #expect(layout == before)

    let folderID = try layout.makeFolder(named: "F", from: [id(layout, "X")])
    #expect(throws: EditError("Only apps and web clips go in folders.")) {
        try layout.move([widgetID], to: .end(.folder(folderID, page: nil)))
    }
}

@Test func anAppDroppedApartIsPinnedAndWrittenWithItsCell() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B")], [app("C"), app("D")]]))
    // Cell 2 is where the next app lands anyway: no pin.
    try layout.move([id(layout, "C")], to: .cell(page: 0, Cell(column: 2, row: 0)))
    #expect(layout.pages[0].pins.isEmpty)
    // Row 2, column 3 leaves a gap.
    try layout.move([id(layout, "D")], to: .cell(page: 0, Cell(column: 3, row: 2)))
    #expect(layout.pages[0].pins == [id(layout, "D"): Cell(column: 3, row: 2)])
    // A is moved after D in the list, but a pinned page is kept in screen order.
    try layout.move([id(layout, "A")], to: .end(.page(0)))
    #expect(names(layout.pages[0].entries) == ["B", "C", "A", "D"])

    let (output, pins) = layout.output
    #expect(pins == [["com.example.D": 11]])
    let payload = output.writePayload(installed: [], pins: pins)
    let pageIDs = try #require(payload["listUniqueIdentifiers"]?.array)
    #expect(pageIDs.count == 1)
    let metadata = try #require(payload["listMetadata"]?[pageIDs[0].string!])
    #expect(metadata["fixedLocations"] == .dict(["com.example.D": .int(11)]))
    #expect(metadata["fixedLocationsGridColumns"] == .int(4))
    #expect(metadata["fixedLocationsGridRows"] == .int(6))

    // Dropping it back in line unpins it.
    try layout.move([id(layout, "D")], to: .before(id(layout, "B")))
    #expect(layout.pages[0].pins.isEmpty)
    #expect(layout.output.layout.writePayload(installed: [])["listMetadata"] == nil)
}

@Test func storedPinsComeBackOnlyForTheirItems() {
    let layout = Layout(dock: [], pages: [[app("A"), app("B")]])
    let edited = EditableLayout(layout, pins: [["com.example.B": 5, "com.example.gone": 7]])
    #expect(edited.pages[0].pins == [id(edited, "B"): Cell(column: 1, row: 1)])
    #expect(edited.output.pins == [["com.example.B": 5]])
}

@Test func aDraftKeptOverAQuitComesBackTheSame() throws {
    var layout = EditableLayout(Layout(dock: [app("Z")], pages: [[app("A"), app("B")], [app("C"), folder("F", [app("D")])]]))
    try layout.move([id(layout, "C")], to: .cell(page: 0, Cell(column: 3, row: 2)))
    try layout.move([id(layout, "B")], to: .end(.parked))
    let (output, pins) = layout.output

    let kept = EditableLayout(output, pins: pins, parked: layout.parked.map(\.written))
    #expect(kept.output.layout == output)
    #expect(kept.output.pins == pins)
    #expect(names(kept.parked) == ["B"])
}

@Test func widgetsGoByTheirOwnName() {
    let layout = Layout(dock: [], pages: [])
    let upNext = widget("medium", extra: [
        "widgetIdentifier": .string("com.apple.CalendarWidget.CalendarUpNextWidget"),
        "containerBundleIdentifier": .string("com.apple.mobilecal")
    ])
    let names = ["com.apple.mobilecal": "Calendar", "com.example.app": "Example"]
    // The same name whether or not the app's name is known.
    #expect(layout.title(of: upNext, appNames: names) == "Calendar Up Next")
    #expect(layout.title(of: upNext, appNames: [:]) == "Calendar Up Next")
    // A widget named only "widget" goes by its app's name.
    let plain = widget("small", extra: ["containerBundleIdentifier": .string("com.example.app")])
    #expect(layout.title(of: plain, appNames: names) == "Example")
    #expect(layout.title(of: plain, appNames: [:]) == "widget")
    #expect(layout.title(of: .app("com.example.app", offloaded: true), appNames: names) == "Example")
    #expect(layout.title(of: .app("com.example.app", offloaded: true), appNames: [:]) == "app:com.example.app")
}

@Test func foldersAreMadeInPlaceAndTakenApart() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B"), app("C"), app("D")], (1...10).map { app("N\($0)") }]))
    let ids = [id(layout, "B"), id(layout, "D")] + (1...10).map { id(layout, "N\($0)") }
    let folderID = try layout.makeFolder(named: "Mix", from: ids)
    #expect(names(layout.pages[0].entries) == ["A", "Mix", "C"])
    let folderEntry = try #require(layout.entry(folderID))
    #expect(folderEntry.folderPages?.map(\.count) == [9, 3])

    let written = layout.output.layout.pages[0][1]
    #expect(written.raw["listType"] == .string("folder"))
    #expect(written.raw["iconLists"]?.array?.count == 2)

    layout.rename(folder: folderID, to: "Renamed")
    #expect(layout.entry(folderID)?.item.displayName == "Renamed")

    let parked = layout.dissolve(folder: folderID)
    #expect(parked == 0)
    #expect(names(layout.pages[0].entries) == ["A", "B", "D"] + (1...10).map { "N\($0)" } + ["C"])
}

@Test func anAppDroppedOnAnotherMakesAFolderWhereThatOneWas() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B"), app("C")], [app("D")]]))
    let folderID = try layout.makeFolder(named: "Folder", from: [id(layout, "A"), id(layout, "C")], at: id(layout, "C"))
    #expect(names(layout.pages[0].entries) == ["B", "Folder"])
    #expect(layout.entry(folderID)?.folderPages.map { names($0[0]) } == ["C", "A"])
}

@Test func droppingAfterAnItemSkipsTheOnesBeingMoved() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B"), app("C"), app("D")]]))
    try layout.move([id(layout, "B"), id(layout, "D")], to: .after(id(layout, "A")))
    #expect(names(layout.pages[0].entries) == ["A", "B", "D", "C"])
    try layout.move([id(layout, "A")], to: .after(id(layout, "C")))
    #expect(names(layout.pages[0].entries) == ["B", "D", "C", "A"])
}

@Test func droppingAfterTheLastItemGoesAtTheEnd() throws {
    var layout = EditableLayout(Layout(dock: [app("D")], pages: [[folder("F", [app("f1")]), app("A"), app("B"), app("C")]]),
                                pins: [], parked: [app("P")], toDelete: [app("X"), app("Y")])
    try layout.move([id(layout, "A")], to: .after(id(layout, "D")))
    try layout.move([id(layout, "B")], to: .after(id(layout, "f1")))
    try layout.move([id(layout, "C")], to: .after(id(layout, "P")))
    try layout.move([id(layout, "X")], to: .after(id(layout, "Y")))
    #expect(names(layout.dock) == ["D", "A"])
    #expect(names(layout.entry(id(layout, "F"))!.contents) == ["f1", "B"])
    #expect(names(layout.parked) == ["P", "C"])
    #expect(names(layout.toDelete) == ["Y", "X"])
    // In front of one in a folder or Parking.
    try layout.move([id(layout, "A")], to: .before(id(layout, "f1")))
    try layout.move([id(layout, "D")], to: .before(id(layout, "P")))
    #expect(names(layout.entry(id(layout, "F"))!.contents) == ["A", "f1", "B"])
    #expect(names(layout.parked) == ["D", "P", "C"])
}

@Test func aSpotThatIsGoneIsRefused() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B")], (1...24).map { app("P\($0)") }]))
    let before = layout, a = id(layout, "A")
    let spot = EditError("That spot changed during the drag. Drop it again."), page = EditError("That page changed during the drag. Drop it again.")
    #expect(throws: spot) { try layout.move([a], to: .before(999)) }
    #expect(throws: spot) { try layout.move([a], to: .after(999)) }
    #expect(throws: page) { try layout.move([a], to: .end(.page(2))) }
    #expect(throws: page) { try layout.move([a], to: .cell(page: 2, Cell(column: 0, row: 0))) }
    #expect(throws: EditError("That folder changed during the drag. Drop it again.")) { try layout.move([a], to: .end(.folder(999, page: nil))) }
    // Two from the last cell on don't fit.
    #expect(throws: EditError("Page 1 is full. Drop it on another page, or on New Page.")) {
        try layout.move([a, id(layout, "B")], to: .cell(page: 0, Cell(column: 3, row: 5)))
    }
    #expect(layout == before)
    try layout.move([a], to: .newPage(1))
    #expect(names(layout.pages[1].entries) == ["A"])
}

@Test func droppingBesideAnAppSetApartTakesTheCellNextToIt() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("P")], [app("X"), app("Y")]]),
                                pins: [["com.example.P": 12]])
    try layout.move([id(layout, "X")], to: .after(id(layout, "P")))
    #expect(layout.cell(of: id(layout, "X")) == Cell(number: 13, columns: 4))
    try layout.move([id(layout, "Y")], to: .before(id(layout, "P")))
    #expect(layout.cell(of: id(layout, "Y")) == Cell(number: 11, columns: 4))
    // Two in front of it take the two cells before it.
    try layout.move([id(layout, "X"), id(layout, "Y")], to: .before(id(layout, "P")))
    #expect([id(layout, "X"), id(layout, "Y")].map { layout.cell(of: $0)?.number(columns: 4) } == [10, 11])
}

@Test func aSelectionDroppedBesideOneOfItsOwnAppsStaysThere() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("Y")], [app("X")]]), pins: [["com.example.Y": 12]])
    // Y is set apart and moves with X: they go from Y's cell.
    try layout.move([id(layout, "Y"), id(layout, "X")], to: .before(id(layout, "Y")))
    #expect([id(layout, "Y"), id(layout, "X")].map { layout.cell(of: $0)?.number(columns: 4) } == [12, 13])
    // An app from the App Library dropped beside it takes the next cell.
    let added = try layout.add([app("Z")], to: .after(id(layout, "X")))
    #expect(layout.cell(of: added[0])?.number(columns: 4) == 14)

    // All of a folder's apps dropped on one of them change nothing, and dropping next to a folder
    // the move empties still works.
    var folders = EditableLayout(Layout(dock: [], pages: [[app("B"), folder("F", [app("f1"), app("f2")]), app("C")]]))
    let before = folders
    try folders.move([id(folders, "f1"), id(folders, "f2")], to: .before(id(folders, "f1")))
    #expect(folders == before)
    try folders.move([id(folders, "f1"), id(folders, "f2")], to: .after(id(folders, "B")))
    #expect(names(folders.pages[0].entries) == ["B", "f1", "f2", "C"])
}

@Test func aMixedSelectionThatCantGoFromItsOwnAppsCellGoesInLine() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[widget("small")], [widget("small"), app("P"), app("A")]]),
                                pins: [[:], ["com.example.P": 2]])
    let ids = [layout.pages[0].entries[0].id, layout.pages[1].entries[0].id, id(layout, "P")]
    // From P's cell, P would land in front of it; in line, the selection stays in order before A.
    try layout.move(ids, to: .before(id(layout, "P")))
    #expect(layout.pages[1].entries.map(\.id) == ids + [id(layout, "A")])
    #expect(layout.pages[1].pins.isEmpty)
}

@Test func appsThatDontFitBesideAnAppSetApartGoInLine() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("P")], [app("X"), app("Y"), app("W")]]),
                                pins: [["com.example.P": 12]])
    try layout.move([id(layout, "W")], to: .cell(page: 0, Cell(number: 11, columns: 4)))
    // Cell 10 is free but 11 isn't, so Y would land after P: both go in line instead.
    try layout.move([id(layout, "X"), id(layout, "Y")], to: .before(id(layout, "P")))
    #expect([id(layout, "X"), id(layout, "Y")].map { layout.cell(of: $0)?.number(columns: 4) } == [1, 2])
}

@Test func emptiedFoldersDisappear() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[folder("F", [app("A")]), app("B")]]))
    try layout.move([id(layout, "A")], to: .end(.page(0)))
    #expect(names(layout.pages[0].entries) == ["B", "A"])
}

@Test func sortingLeavesWidgetsAndPinsInPlace() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[widget("small"), app("C"), app("A"), app("D"), app("B")]]))
    try layout.move([id(layout, "D")], to: .cell(page: 0, Cell(column: 0, row: 5)))
    layout.sort(.page(0)) { ($0.item.displayName ?? "") < ($1.item.displayName ?? "") }
    #expect(layout.pages[0].entries[0].isWidget)
    #expect(names(Array(layout.pages[0].entries.dropFirst())) == ["A", "B", "C", "D"])
    #expect(layout.pages[0].pins[id(layout, "D")] == Cell(column: 0, row: 5))
}

@Test func removingAPageParksItsItems() {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A")], [app("B"), app("C")]]))
    layout.removePage(1)
    #expect(names(layout.parked) == ["B", "C"])
    #expect(layout.output.layout.pages.count == 1)
    #expect(layout.appIDs.contains("com.example.B"))
    #expect(!layout.output.layout.visibleAppIDs.contains("com.example.B"))
}

@Test func appsFromTheAppLibraryGetSpringBoardsForm() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A")]]))
    try layout.add([.app("com.example.new", offloaded: false), .app("com.example.away", offloaded: true)], to: .end(.page(0)))
    let page = layout.output.layout.pages[0]
    #expect(page[1].raw == ["bundleIdentifier": .string("com.example.new"), "displayIdentifier": .string("com.example.new")])
    #expect(page[2].raw == ["displayIdentifier": .string("com.example.away")])
    #expect(page[2].kind == .offloadedApp("com.example.away"))
}

@Test func configuredWidgetsAreWrittenUnderTheirElementID() throws {
    let single = widget("small", extra: ["userSelectedElementIdentifier": .string("E1")])
    let stack = widget("small", extra: ["userSelectedElementIdentifier": .string("E2"), "elements": .array([])])
    let layout = Layout(dock: [], pages: [[single, stack]])
    let page = try #require(layout.writePayload(installed: [])["iconLists"]?.array?.first?.array)
    #expect(page[0]["uniqueIdentifier"] == .string("E1"))
    #expect(page[1]["uniqueIdentifier"] == nil)
}

@Test func aWidgetResizesOnlyWhereItsPageHasRoom() throws {
    let apps = (1...20).map { app("A\($0)") }
    var layout = EditableLayout(Layout(dock: [], pages: [[widget("small")] + apps, [widget("small", extra: ["elements": .array([])])]]))
    let full = layout
    let widgetID = layout.pages[0].entries[0].id
    #expect(throws: EditError("Page 1 has no room for a medium widget. Move something off it first.")) {
        try layout.resize(widget: widgetID, to: "medium")
    }
    #expect(layout == full)

    layout.remove(layout.pages[0].entries.suffix(4).map(\.id))
    try layout.resize(widget: widgetID, to: "medium")
    // Only the size changes in SpringBoard's dictionary, and the apps make way.
    var raw = full.pages[0].entries[0].item.raw
    raw["gridSize"] = .string("medium")
    #expect(layout.pages[0].entries[0].item.raw == raw)
    #expect(layout.cells(of: 0)[1] == Cell(column: 0, row: 2))

    #expect(throws: EditError("Only widgets have sizes.")) { try layout.resize(widget: layout.pages[0].entries[1].id, to: "small") }
    // A stack isn't offered a size.
    #expect(layout.pages[1].entries[0].resizableSize == nil)
}

@Test func aRenamedFolderIsNotNewAndItsAppsDidNotMove() {
    let old = Layout(dock: [], pages: [[folder("Games", [app("A"), app("B")]), app("C")]])
    let new = Layout(dock: [], pages: [[folder("Play", [app("A"), app("B")]), app("C")]])
    let diff = LayoutDiff(from: old, to: new)
    #expect(diff.changes.map(\.kind) == [.renamed(from: "Games")])
    #expect(diff.changes.first?.name == "Play")
}

@Test func aDropThatTheMoveFillsIsRefused() throws {
    // A at row 1 column 1, the widget in the right half, B beside A; row 2 column 1 is empty.
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), widget("small"), app("B")]]))
    #expect(layout.cells(of: 0) == [Cell(column: 0, row: 0), Cell(column: 2, row: 0), Cell(column: 1, row: 0)])
    let before = layout
    // Without A, the widget moves left and covers that cell.
    #expect(throws: EditError("That spot fills up once the item moves. Drop it on another one.")) {
        try layout.move([id(layout, "A")], to: .cell(page: 0, Cell(column: 0, row: 1)))
    }
    #expect(layout == before)
}

@Test func anAppLeavingItsFolderFreesTheFoldersSlot() throws {
    var layout = EditableLayout(Layout(dock: [app("D1"), app("D2"), app("D3"), folder("F", [app("A")])], pages: [[app("B")]]))
    try layout.move([id(layout, "A")], to: .end(.dock))
    #expect(names(layout.dock) == ["D1", "D2", "D3", "A"])
}

@Test func anAppSetApartCantShareItsPageWithACopy() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B")], [app("A")]]))
    try layout.move([layout.pages[0].entries[0].id], to: .cell(page: 0, Cell(column: 0, row: 3)))
    #expect(throws: EditError("An app set apart can't have a second copy on its page.")) {
        try layout.move([layout.pages[1].entries[0].id], to: .end(.page(0)))
    }
}

@Test func appsAreWrittenInTheirCurrentInstallForm() {
    let layout = Layout(dock: [], pages: [[app("Away"), .app("com.example.Back", offloaded: true), folder("F", [app("In")])]])
    let installed = [
        InstalledApp(bundleID: "com.example.Away", name: nil, type: .user, isOffloaded: true),
        InstalledApp(bundleID: "com.example.Back", name: nil, type: .user),
        InstalledApp(bundleID: "com.example.In", name: nil, type: .user, isOffloaded: true)
    ]
    let fixed = layout.matchingInstallState(installed)
    // Offloaded: no bundleIdentifier, the name kept.
    #expect(fixed.pages[0][0].raw == ["displayIdentifier": .string("com.example.Away"), "displayName": .string("Away")])
    #expect(fixed.pages[0][1].raw["bundleIdentifier"] == .string("com.example.Back"))
    #expect(fixed.pages[0][2].kind == .folder([[Item(raw: ["displayIdentifier": .string("com.example.In"), "displayName": .string("In")])]]))
    #expect(fixed.signature == layout.signature)
}

@Test func swappedWidgetsOfOneKindDontReadBackAsTheSame() {
    let first = widget("small")
    let second = widget("small")
    let layout = Layout(dock: [], pages: [[first, second]])
    let swapped = Layout(dock: [], pages: [[second, first]])
    #expect(layout.signature == swapped.signature)
    #expect(!layout.sameWidgetInstances(as: swapped))
    #expect(layout.sameWidgetInstances(as: layout))
    // A read without the id passes.
    let bare = Item(raw: first.raw.filter { $0.key != "displayIdentifier" })
    #expect(layout.sameWidgetInstances(as: Layout(dock: [], pages: [[bare, second]])))
}

@Test func aMoveKeepsTheFolderPageItWasDroppedOn() throws {
    let folderItem = Item(raw: ["displayName": .string("F"), "listType": .string("folder"),
                                "iconLists": .array([[app("A")], [app("B")], [app("C")]].map { .array($0.map(\.value)) })])
    var layout = EditableLayout(Layout(dock: [], pages: [[folderItem]]))
    let folderID = layout.pages[0].entries[0].id
    try layout.move([id(layout, "A")], to: .end(.folder(folderID, page: 1)))
    #expect(layout.entry(folderID)?.folderPages?.map(names) == [["B", "A"], ["C"]])
}

@Test func aFullFolderPagePushesItsLastAppsOntoTheNext() throws {
    var metrics = HomeScreenMetrics.phone
    metrics.folderMaxPages = 2
    var layout = EditableLayout(Layout(dock: [], pages: [[folder("F", (1...9).map { app("f\($0)") }), folder("G", [app("g")]), app("A")], (1...9).map { app("P\($0)") }]),
                                pins: [], metrics: metrics)
    let folderID = id(layout, "F")
    try layout.move([id(layout, "A")], to: .before(id(layout, "f1")))
    #expect(layout.entry(folderID)?.folderPages?.map(names) == [["A"] + (1...8).map { "f\($0)" }, ["f9"]])
    let before = layout
    #expect(throws: EditError("The folder is full: it holds 18 apps. Put it in a second folder.")) {
        try layout.move((1...9).map { id(layout, "P\($0)") }, to: .end(.folder(folderID, page: 0)))
    }
    #expect(throws: EditError("Folders can't go in folders.")) { try layout.move([id(layout, "G")], to: .end(.folder(folderID, page: nil))) }
    #expect(layout == before)
}

@Test func foldersAndWidgetsAreNotSetApart() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[folder("F", [app("A")])], []]))
    #expect(throws: EditError("Folders and widgets can't sit apart. Drop it next to an item, or on the next free spot.")) {
        try layout.move([id(layout, "F")], to: .cell(page: 1, Cell(column: 0, row: 3)))
    }
    try layout.move([id(layout, "F")], to: .cell(page: 1, Cell(column: 0, row: 0)))
    #expect(names(layout.pages[1].entries) == ["F"])
}

@Test func fillingFromTheStartClosesGapsAndEmptyPages() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A")], [], (1...24).map { app("P\($0)") }]))
    layout.fillFromStart()
    #expect(layout.pages.map(\.entries.count) == [24, 1])
    #expect(names(layout.pages[0].entries).prefix(2) == ["A", "P1"])
    #expect(names(layout.pages[1].entries) == ["P24"])
}

@Test func appsTakenOutOfAFolderTakeItsPlaceAndSpillOntoANewPage() throws {
    let before = (1...11).map { app("B\($0)") }, after = (1...12).map { app("C\($0)") }
    var layout = EditableLayout(Layout(dock: [], pages: [before + [folder("F", [app("X"), app("Y"), app("Z")])] + after, [app("N")]]))
    layout.takeAppsOutOfFolders([id(layout, "F")])
    #expect(names(layout.pages[0].entries) == (1...11).map { "B\($0)" } + ["X", "Y", "Z"] + (1...10).map { "C\($0)" })
    #expect(names(layout.pages[1].entries) == ["C11", "C12"])
    #expect(names(layout.pages[2].entries) == ["N"])
}

@Test func appsTakenOutOfAFolderGoToParkingWhenThePagesRunOut() {
    var metrics = HomeScreenMetrics.phone
    metrics.maxPages = 2
    metrics.rows = 1
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), folder("F", (1...8).map { app("f\($0)") })]]), pins: [], metrics: metrics)
    #expect(layout.takeAppsOutOfFolders([id(layout, "F")]) == 1)
    #expect(layout.pages.map { names($0.entries) } == [["A", "f1", "f2", "f3"], ["f4", "f5", "f6", "f7"]])
    #expect(names(layout.parked) == ["f8"])
}

@Test func sortingAcrossPagesKeepsWidgetsOnTheirPageFirst() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("C"), widget("small"), app("A")], [app("B")]]))
    layout.sortAcrossPages { ($0.item.displayName ?? "") < ($1.item.displayName ?? "") }
    #expect(layout.pages.count == 1)
    #expect(layout.pages[0].entries.first?.isWidget == true)
    #expect(names(layout.pages[0].entries.dropFirst().map { $0 }) == ["A", "B", "C"])
}

@Test func aCopyOfAnAppSetApartGoesToParkingWhenItsFolderIsTakenApart() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), folder("F", [app("A"), app("B")])]]))
    try layout.move([layout.pages[0].entries[0].id], to: .cell(page: 0, Cell(column: 0, row: 3)))
    #expect(layout.takeAppsOutOfFolders([id(layout, "F")]) == 1)
    #expect(names(layout.pages[0].entries).sorted() == ["A", "B"])
    #expect(names(layout.parked) == ["A"])
}

@Test func widgetsPastTheLastPageGoToParking() {
    var metrics = HomeScreenMetrics.phone
    metrics.maxPages = 2
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A")], [app("B")], [widget("small")]]), pins: [], metrics: metrics)
    #expect(layout.sortAcrossPages { ($0.item.displayName ?? "") < ($1.item.displayName ?? "") } == 1)
    #expect(layout.parked.first?.isWidget == true)
    #expect(names(layout.pages[0].entries) == ["A", "B"])
}

@Test func appsGoingToToDeleteLeaveTheLayoutAndAFoldersAppsGoWithIt() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), folder("F", [app("B"), app("C")]), widget("small")]]))
    try layout.move([id(layout, "A"), id(layout, "F")], to: .end(.toDelete))
    #expect(names(layout.toDelete) == ["A", "B", "C"])
    #expect(layout.output.layout.pages.map { $0.map { $0.displayName ?? "?" } } == [["?"]])
    #expect(layout.appIDs.contains("com.example.B"))
    try layout.move([id(layout, "B")], to: .end(.page(0)))
    #expect(names(layout.toDelete) == ["A", "C"])
    #expect(names(layout.pages[0].entries) == ["?", "B"])
}

@Test func onlyAppsGoToToDelete() {
    let clip = Item(raw: ["displayIdentifier": .string("clip"), "webClipURL": .string("https://example.com"), "displayName": .string("Clip")])
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), widget("small"), folder("F", [app("B"), clip])]]))
    let before = layout
    #expect(throws: EditError.self) { try layout.move([layout.pages[0].entries[1].id], to: .end(.toDelete)) }
    #expect(throws: EditError.self) { try layout.move([id(layout, "F")], to: .end(.toDelete)) }
    #expect(layout == before)
}

@Test func aMoveBesideToDeleteOnlyReordersIt() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B"), app("C")]]))
    try layout.move([id(layout, "A"), id(layout, "B")], to: .end(.toDelete))
    let before = layout
    #expect(throws: EditError.self) { try layout.move([id(layout, "C")], to: .before(id(layout, "A"))) }
    #expect(throws: EditError.self) { try layout.add([app("D")], to: .after(id(layout, "B"))) }
    #expect(layout == before)
    try layout.move([id(layout, "B")], to: .before(id(layout, "A")))
    #expect(names(layout.toDelete) == ["B", "A"])
}

@Test func aSafariWebAppDoesntGoToToDelete() {
    let webApp = Item(raw: ["bundleIdentifier": .string("com.apple.mobilesafari"), "displayIdentifier": .string("com.apple.WebKit.PushBundle.1"),
                            "displayName": .string("Web")])
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), webApp]]))
    #expect(throws: EditError.self) { try layout.move([layout.pages[0].entries[1].id], to: .end(.toDelete)) }
    #expect(layout.toDelete.isEmpty)
}

@Test func groupsTakeTheirPagesAndTheRestFillsTheOthers() throws {
    var layout = EditableLayout(Layout(dock: [app("D")], pages: [
        [widget("large"), app("A"), app("B")], [app("C"), folder("F", [app("E"), app("G")])], [widget("small"), app("H")]
    ]))
    #expect(layout.iconRoom(on: 0...0) == 8)
    #expect(layout.iconRoom(on: 5...5) == 24)
    let group = PageGroup([id(layout, "H"), id(layout, "E")], pages: 0...0)
    let rest = [id(layout, "F"), id(layout, "C"), id(layout, "B")]
    #expect(layout.layOut([group], rest: rest) == 0)
    // A was in neither, so it follows the rest; page 3 keeps only its widget.
    #expect(layout.pages.map { names($0.entries) } == [["?", "H", "E"], ["F", "C", "B", "A"], ["?"]])
    #expect(names(layout.entry(id(layout, "F"))!.contents) == ["G"])
    #expect(names(layout.dock) == ["D"])
}

@Test func withoutARestTheOtherAppsStayOrMoveToANewPage() {
    let full = (0..<24).map { app("A\($0)") }
    var layout = EditableLayout(Layout(dock: [], pages: [full, [app("B")], [app("C"), app("D")]]))
    layout.layOut([PageGroup([id(layout, "C")], pages: 0...0), PageGroup([id(layout, "D")], pages: 2...2, only: true)])
    #expect(layout.pages.map(\.entries.count) == [24, 1, 1, 1])
    #expect(names(layout.pages[0].entries).first == "C")
    #expect(names(layout.pages[1].entries) == ["B"])
    #expect(names(layout.pages[2].entries) == ["D"])
    #expect(names(layout.pages[3].entries) == ["A23"])
}

@Test func aGroupTooBigForItsPagesGoesOnToNewOnesAndSharesTheLast() {
    var metrics = HomeScreenMetrics.phone
    metrics.maxPages = 2
    var layout = EditableLayout(Layout(dock: [], pages: [[app("B")], (0..<24).map { app("A\($0)") }, [app("C")]]), pins: [], metrics: metrics)
    let group = PageGroup((0..<24).map { id(layout, "A\($0)") } + [id(layout, "C")], pages: 0...0)
    #expect(layout.layOut([group], rest: []) == 0)
    #expect(layout.pages.map(\.entries.count) == [24, 2])
    #expect(names(layout.pages[1].entries) == ["C", "B"])
}

@Test func whatAGroupPushesOffItsPageDoesntMoveAnotherGroupsPage() {
    let full = (0..<24).map { app("A\($0)") }
    var layout = EditableLayout(Layout(dock: [], pages: [full, [app("B")], [app("C")], [app("D"), app("E")]]))
    layout.layOut([PageGroup([id(layout, "D")], pages: 0...0), PageGroup([id(layout, "E")], pages: 2...2)])
    #expect(names(layout.pages[0].entries).first == "D")
    #expect(names(layout.pages[2].entries) == ["E", "C"])
    #expect(names(layout.pages[3].entries) == ["A23"])
}

@Test func runningOutOfPagesKeepsTheWidgets() {
    var metrics = HomeScreenMetrics.phone
    metrics.maxPages = 2
    let full = (0..<24).map { app("A\($0)") }
    var layout = EditableLayout(Layout(dock: [], pages: [full, [widget("small"), app("B")]]), pins: [], metrics: metrics)
    #expect(layout.layOut([PageGroup([id(layout, "B")], pages: 0...0)]) == 0)
    #expect(layout.pages.map { names($0.entries).first } == ["B", "?"])
    #expect(names(layout.pages[1].entries) == ["?", "A23"])
    #expect(layout.parked.isEmpty)
}

@Test func runningOutOfPagesKeepsTheGroupsPageNumbers() {
    var metrics = HomeScreenMetrics.phone
    metrics.maxPages = 3
    let icons = (0..<21).map { app("G\($0)") }
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A")], [widget("small")] + icons, [widget("small"), app("H")]]), pins: [], metrics: metrics)
    let parked = layout.layOut([PageGroup(icons.indices.map { id(layout, "G\($0)") }, pages: 1...1), PageGroup([id(layout, "H")], pages: 2...2)])
    #expect(names(layout.pages[0].entries).first == "A")
    #expect(names(layout.pages[1].entries).contains("G0"))
    #expect(names(layout.pages[2].entries).contains("H"))
    #expect(layout.pages.count == 3)
    #expect(layout.parked.count == parked)
}

@Test func anEmptiedPageTakesWhatMadeWay() {
    let full = (0..<24).map { app("A\($0)") }
    var layout = EditableLayout(Layout(dock: [], pages: [[app("Notes")], [app("B")], full]))
    layout.layOut([PageGroup([id(layout, "Notes")], pages: 2...2)])
    #expect(layout.pages.count == 3)
    #expect(names(layout.pages[0].entries) == ["A23"])
    #expect(names(layout.pages[2].entries).first == "Notes")
}

@Test func theRestCanShareAGroupsPage() {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B")], [app("Maps"), app("C")]]))
    let rest = ["A", "B", "C"].map { id(layout, $0) }
    layout.layOut([PageGroup([id(layout, "Maps")], pages: 0...0)], rest: rest, restFrom: 0, restOn: 0...0)
    #expect(layout.pages.map { names($0.entries) } == [["Maps", "A", "B", "C"]])
}

@Test func runningOutOfPagesKeepsWebClips() throws {
    let clip = Item(raw: ["displayIdentifier": .string("clip"), "webClipURL": .string("https://example.com"), "displayName": .string("Clip")])
    var metrics = HomeScreenMetrics.phone
    metrics.maxPages = 2
    // The last page has room, though a group is on it.
    var layout = EditableLayout(Layout(dock: [], pages: [(0..<23).map { app("A\($0)") } + [clip], [app("Notes"), app("Maps")]]), pins: [], metrics: metrics)
    #expect(layout.layOut([PageGroup([id(layout, "Maps")], pages: 0...0), PageGroup([id(layout, "Notes")], pages: 1...1)]) == 0)
    #expect(names(layout.pages[1].entries) == ["Notes", "Clip"])

    // Full pages: an app goes to Parking instead.
    layout = EditableLayout(Layout(dock: [], pages: [(0..<23).map { app("A\($0)") } + [clip], (0..<24).map { app("B\($0)") }]), pins: [], metrics: metrics)
    let new = try layout.add([app("New")], to: .end(.parked))
    #expect(layout.layOut([PageGroup(new, pages: 0...0)]) == 1)
    #expect(layout.parked.count == 1)
    #expect(layout.parked.first?.appID != nil)
    #expect(layout.pages.flatMap { names($0.entries) }.contains("Clip"))
}

@Test func aWebClipTakesAnAppsPlaceWhenEveryPageIsFull() {
    let clip = Item(raw: ["displayIdentifier": .string("clip"), "webClipURL": .string("https://example.com"), "displayName": .string("Clip")])
    var metrics = HomeScreenMetrics.phone
    metrics.maxPages = 2
    metrics.rows = 1
    var layout = EditableLayout(Layout(dock: [], pages: [["A", "B", "C", "D"].map(app), ["E", "F", "G"].map(app) + [clip]]),
                                pins: [], parked: [app("New")], metrics: metrics)
    #expect(layout.layOut([PageGroup([id(layout, "New")], pages: 1...1)]) == 1)
    #expect(layout.pages.map { names($0.entries) } == [["A", "B", "C", "D"], ["New", "E", "F", "Clip"]])
    #expect(names(layout.parked) == ["G"])
}

@Test func aGroupWithoutPagesGoesAfterEverythingElse() {
    let layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B")], [app("C")]]))
    var kept = layout, filled = layout
    kept.layOut([PageGroup([id(layout, "A")], pages: nil)])
    #expect(kept.pages.map { names($0.entries) } == [["B"], ["A", "C"]])
    filled.layOut([PageGroup([id(layout, "A")], pages: nil)], rest: [id(layout, "C")])
    #expect(filled.pages.map { names($0.entries) } == [["C", "B"], ["A"]])
}

@Test func whatNoPageHasRoomForGoesToParking() {
    var metrics = HomeScreenMetrics.phone
    metrics.rows = 3
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A")]]), pins: [], parked: [widget("large")], metrics: metrics)
    let wide = layout.parked[0].id
    #expect(layout.layOut([], rest: [wide, id(layout, "A")]) == 1)
    #expect(layout.layOut([PageGroup([wide], pages: 0...0)]) == 1)
    #expect(layout.pages.map { names($0.entries) } == [["A"]])
    #expect(layout.parked.map(\.id) == [wide])
}

/// The metrics a 12.9-inch iPad Pro reports.
private let padMetrics = HomeScreenMetrics(.dict([
    "homeScreenIconColumns": .int(5), "homeScreenIconRows": .int(6), "homeScreenIconWidth": .int(68),
    "homeScreenIconDockMaxCount": .int(26), "homeScreenWidth": .int(1024), "homeScreenHeight": .int(1366)
]))

@Test func anIPadPageHoldsWidgetsByTheirSizeThere() throws {
    let apps = (1...21).map { app("P\($0)") }
    var layout = EditableLayout(Layout(dock: (1...4).map { app("D\($0)") }, pages: [apps + [widget("medium")], [app("X"), app("Y")]]),
                                pins: [], metrics: padMetrics)
    // 21 apps and 2 cells of widget leave one cell of 24.
    try layout.move([id(layout, "X")], to: .before(id(layout, "P1")))
    #expect(throws: EditError.self) { try layout.move([id(layout, "Y")], to: .before(id(layout, "P1"))) }
    try layout.move([id(layout, "Y")], to: .end(.dock))
    #expect(layout.dock.count == 5)
}

@Test func anIPadTakesNoGapsYet() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B")], [app("C")]]), pins: [], metrics: padMetrics)
    let before = layout
    #expect(throws: EditError.self) { try layout.move([id(layout, "C")], to: .cell(page: 0, Cell(column: 3, row: 4))) }
    #expect(layout == before)
    // The next free cell leaves no gap.
    try layout.move([id(layout, "C")], to: .cell(page: 0, Cell(column: 2, row: 0)))
    #expect(names(layout.pages[0].entries) == ["A", "B", "C"])
    #expect(layout.output.pins.flatMap(\.keys).isEmpty)
}

@Test func aCopyOfAnAppMovesAsRead() throws {
    let copy = Item(raw: ["bundleIdentifier": .string("com.example.A"), "displayIdentifier": .string("1D1BF581"),
                          "iconLists": .array([]), "iconType": .string("app")])
    var layout = EditableLayout(Layout(dock: [], pages: [[app("A"), app("B"), copy]]), pins: [], metrics: padMetrics)
    try layout.move([layout.pages[0].entries[2].id], to: .before(id(layout, "A")))
    let payload = layout.output.layout.writePayload(installed: [InstalledApp(bundleID: "com.example.A", name: nil, type: .user)])
    #expect(payload["iconLists"]?.array?.first?.array?.first == copy.value)
    #expect(payload["ignored"] == .array([]))
}
