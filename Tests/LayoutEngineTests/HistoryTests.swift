import Foundation
import Testing
@testable import LayoutEngine

private func app(_ name: String) -> Item {
    try! Item(.dict([
        "bundleIdentifier": .string("com.example.\(name)"),
        "displayIdentifier": .string("com.example.\(name)"),
        "displayName": .string(name)
    ]))
}

private func folder(_ name: String, _ apps: [Item]) -> Item {
    folder(name, [apps])
}

private func folder(_ name: String, _ pages: [[Item]]) -> Item {
    try! Item(.dict([
        "displayName": .string(name),
        "listType": .string("folder"),
        "iconLists": .array(pages.map { .array($0.map(\.value)) })
    ]))
}

private func widget(_ size: String, id: String = UUID().uuidString) -> Item {
    try! Item(.dict([
        "displayIdentifier": .string(id),
        "elementType": .string("widget"),
        "gridSize": .string(size),
        "widgetIdentifier": .string("com.example.widget")
    ]))
}

private func names(_ diff: LayoutDiff, _ kind: LayoutDiff.Change.Kind) -> [String] {
    diff.changes.filter { $0.kind == kind }.map(\.name)
}

@Test func sameLayoutHasNoChanges() {
    let layout = Layout(dock: [app("Phone")], pages: [[app("Maps"), app("Notes")], [app("Clock")]])
    #expect(LayoutDiff(from: layout, to: layout).isEmpty)
}

@Test func reportsAddedRemovedAndMovedApps() {
    let old = Layout(dock: [app("Phone")], pages: [[app("Maps"), app("Notes")], [app("Clock")]])
    let new = Layout(dock: [app("Phone")], pages: [[app("Maps"), app("Strava")], [app("Clock"), app("Notes")]])
    let diff = LayoutDiff(from: old, to: new)
    #expect(names(diff, .added) == ["Strava"])
    #expect(diff.changes.first { $0.name == "Notes" }?.kind == .moved(from: Place(.page(0))))
    #expect(diff.changes.first { $0.name == "Notes" }?.place == Place(.page(1)))
    #expect(diff.removedPages.isEmpty)
}

@Test func removingAPageDoesNotMoveTheAppsAfterIt() {
    let old = Layout(dock: [], pages: [[app("Maps")], [app("Notes"), app("Books")], [app("Clock"), app("Files")]])
    let new = Layout(dock: [], pages: [[app("Maps")], [app("Clock"), app("Files")]])
    let diff = LayoutDiff(from: old, to: new)
    #expect(diff.pageOrigins == [0, 2])
    #expect(diff.removedPages == [1])
    #expect(diff.changes.map(\.kind) == [.removed, .removed])
}

@Test func followsAppsIntoFoldersAndNoticesReordering() {
    let old = Layout(dock: [], pages: [[app("Maps"), app("Notes"), folder("Tools", [app("Clock")])]])
    let new = Layout(dock: [], pages: [[folder("Tools", [app("Clock"), app("Notes")]), app("Maps")]])
    let diff = LayoutDiff(from: old, to: new)
    #expect(diff.changes == [LayoutDiff.Change(kind: .moved(from: Place(.page(0))), name: "Notes",
                                                identity: "app:com.example.Notes", place: Place(.page(0), folder: "Tools"))])
    #expect(diff.reordered == [Place(.page(0))])
    #expect(diff.reorderedNames == [Place(.page(0)): ["Maps"]])
}

@Test func namesTheAppThatMovedWithinAPage() {
    let old = Layout(dock: [], pages: [[app("A"), app("B"), app("C"), app("D"), app("E")]])
    let new = Layout(dock: [], pages: [[app("E"), app("A"), app("B"), app("C"), app("D")]])
    #expect(LayoutDiff(from: old, to: new).reorderedNames == [Place(.page(0)): ["E"]])
}

@Test func itemsFillTheFirstCellWhereTheyFit() {
    let page = [widget("small"), app("A"), app("B"), app("C"), app("D"), app("E"), widget("medium"), app("F")]
    let cells = placeOnGrid(page.map { $0.span(on: .phone) }, columns: 4)
    #expect(cells.map { [$0.column, $0.row] } == [[0, 0], [2, 0], [3, 0], [2, 1], [3, 1], [0, 2], [0, 3], [1, 2]])
}

@Test func layoutFilesKeepTheirDeviceAndReadBareIconState() throws {
    let layout = Layout(dock: [app("Phone")], pages: [[app("Maps")]])
    let file = LayoutFile(layout: layout, udid: "0000-1", deviceName: "iPhone", date: Date(timeIntervalSince1970: 1_765_555_555))
    let read = try LayoutFile(data: file.data())
    #expect(read.layout == layout && read.udid == "0000-1" && read.deviceName == "iPhone" && read.date == file.date)

    let bare = try LayoutFile(data: layout.iconState.binaryData())
    #expect(bare.layout == layout && bare.udid == nil)
    #expect(throws: LayoutError.self) { try LayoutFile(data: PlistValue.dict(["format": .string("other")]).binaryData()) }
}

@Test func swappedPagesAreMatchedWithoutMovingTheirApps() {
    let old = Layout(dock: [], pages: [[app("Maps")], [app("Notes"), app("Books")], [app("Clock"), app("Files")]])
    let new = Layout(dock: [], pages: [[app("Maps")], [app("Clock"), app("Files")], [app("Notes"), app("Books")]])
    let diff = LayoutDiff(from: old, to: new)
    #expect(diff.pageOrigins == [0, 2, 1])
    #expect(diff.movedPages == [1, 2])
    #expect(diff.changes.isEmpty)
}

@Test func aDuplicateAppKeepsTheCopyThatStayed() {
    let old = Layout(dock: [], pages: [[app("Maps"), app("Notes")], [app("Maps"), app("Clock")]])
    let new = Layout(dock: [], pages: [[app("Notes")], [app("Maps"), app("Clock")]])
    let diff = LayoutDiff(from: old, to: new)
    #expect(diff.changes == [LayoutDiff.Change(kind: .removed, name: "Maps", identity: "app:com.example.Maps",
                                                place: Place(.page(0)))])
}

@Test func widgetResizesAndFolderPageMovesShow() {
    let old = Layout(dock: [], pages: [[widget("small", id: "W"), folder("Tools", [[app("A"), app("B")], [app("C")]])]])
    let new = Layout(dock: [], pages: [[widget("medium", id: "W"), folder("Tools", [[app("A")], [app("B"), app("C")]])]])
    let diff = LayoutDiff(from: old, to: new)
    #expect(diff.changes.map(\.kind) == [.resized(from: "small", to: "medium")])
    #expect(diff.reordered == [Place(.page(0), folder: "Tools")])
    #expect(diff.reorderedNames == [Place(.page(0), folder: "Tools"): []])

    // A widget that moved to another page and changed size shows both.
    let page = ["A", "B", "C"].map { app($0) }
    let moved = LayoutDiff(from: Layout(dock: [], pages: [[widget("small", id: "W")] + page, [app("D")]]),
                           to: Layout(dock: [], pages: [page, [app("D"), widget("large", id: "W")]]))
    #expect(moved.changes.map(\.kind) == [.moved(from: Place(.page(0))), .resized(from: "small", to: "large")])
}

@Test func anAppAddedFromTheLibraryTakesItsInstalledName() {
    let old = Layout(dock: [], pages: [[app("Maps")]])
    let new = Layout(dock: [], pages: [[app("Maps"), Item.app("com.example.Strava", offloaded: false)]])
    #expect(names(LayoutDiff(from: old, to: new, appNames: ["com.example.Strava": "Strava"]), .added) == ["Strava"])
}
