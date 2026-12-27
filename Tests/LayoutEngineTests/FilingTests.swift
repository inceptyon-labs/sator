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

/// Each page's items by name, a folder as "Name[apps]".
private func pages(_ layout: EditableLayout) -> [[String]] {
    layout.pages.map { page in
        page.entries.map { entry in
            entry.isFolder ? "\(entry.item.displayName ?? "?")[\(entry.contents.map { $0.item.displayName ?? $0.appID ?? "?" }.joined(separator: ","))]"
                : entry.item.displayName ?? entry.appID ?? "?"
        }
    }
}

@Test func aRuleForTheAppWinsOverOneForItsCategory() {
    let rules = [
        FilingRule(match: .category("Games"), destination: .folder("Games")),
        FilingRule(match: .app(bundleID: "com.example.Chess", name: "Chess"), destination: .page(1)),
    ]
    #expect(FilingRule.destination(for: "com.example.Chess", category: "Games", rules: rules, othersToLibrary: false) == .page(1))
    #expect(FilingRule.destination(for: "com.example.Golf", category: "Games", rules: rules, othersToLibrary: false) == .folder("Games"))
    #expect(FilingRule.destination(for: "com.example.Notes", category: "Productivity", rules: rules, othersToLibrary: false) == nil)
    #expect(FilingRule.destination(for: "com.example.Notes", category: nil, rules: rules, othersToLibrary: true) == .appLibrary)
}

@Test func filingPutsAnAppInItsFolderOrMakesTheFolder() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("Maps"), folder("Games", [app("Chess")]), app("Golf")], [app("Notes")]]))
    try layout.file("com.example.Golf", offloaded: false, to: .folder("games"))
    #expect(pages(layout) == [["Maps", "Games[Chess,Golf]"], ["Notes"]])
    // From the App Library, into a folder that isn't there yet: made at the end of the last page.
    try layout.file("com.example.Slack", offloaded: false, to: .folder("Work"))
    #expect(pages(layout) == [["Maps", "Games[Chess,Golf]"], ["Notes", "Work[com.example.Slack]"]])
    // On a page, the folder is made where the app is.
    try layout.file("com.example.Maps", offloaded: false, to: .folder("Travel"))
    #expect(pages(layout) == [["Travel[Maps]", "Games[Chess,Golf]"], ["Notes", "Work[com.example.Slack]"]])
}

@Test func filingMovesToAPageOrTheAppLibrary() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[app("Maps"), app("Golf")], [app("Notes")]]))
    try layout.file("com.example.Golf", offloaded: false, to: .page(2))
    #expect(pages(layout) == [["Maps"], ["Notes", "Golf"]])
    try layout.file("com.example.Maps", offloaded: false, to: .appLibrary)
    #expect(!layout.appIDs.contains("com.example.Maps"))
    #expect(throws: EditError.self) { try layout.file("com.example.Notes", offloaded: false, to: .page(5)) }
}

@Test func filingLeavesAnAppThatsAlreadyThere() throws {
    var layout = EditableLayout(Layout(dock: [], pages: [[folder("Games", [app("Chess")]), app("Maps")], [app("Notes")]]))
    let before = layout.output
    try layout.file("com.example.Chess", offloaded: false, to: .folder("Games"))
    try layout.file("com.example.Maps", offloaded: false, to: .page(1))
    #expect(layout.output == before)
}

@Test func filingMakesAPageForAFolderWhenTheLastIsFull() throws {
    let full = (1...24).map { app("P\($0)") }
    var layout = EditableLayout(Layout(dock: [], pages: [full]), toDelete: [app("Gone")])
    try layout.file("com.example.Slack", offloaded: false, to: .folder("Work"))
    #expect(pages(layout) == [(1...24).map { "P\($0)" }, ["Work[com.example.Slack]"]])
    let before = layout
    #expect(try !layout.file("com.example.Absent", offloaded: false, to: .appLibrary))
    #expect(throws: EditError("It's in To Delete.")) { try layout.file("com.example.Gone", offloaded: false, to: .page(1)) }
    #expect(layout == before)
}

@Test func changedPlacesNameThePagesAndTheDock() {
    let old = Layout(dock: [app("Phone")], pages: [[app("Maps")], [app("Notes")], [app("Clock")]])
    #expect(LayoutDiff(from: old, to: Layout(dock: [app("Phone")], pages: [[app("Maps")], [app("Notes"), app("Strava")], [app("Clock")]])).changedPlaces
            == ["page 2 changed"])
    #expect(LayoutDiff(from: old, to: Layout(dock: [], pages: [[app("Maps"), app("Phone")], [app("Notes")], [app("Clock"), app("Strava")]])).changedPlaces
            == ["pages 1 and 3 changed", "the dock changed"])
}
