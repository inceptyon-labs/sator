import Foundation
import Testing
@testable import LayoutEngine

private func app(_ name: String, _ extra: [String: PlistValue] = [:]) -> Item {
    Item(raw: [
        "bundleIdentifier": .string("com.example.\(name)"),
        "displayIdentifier": .string("com.example.\(name)"),
        "displayName": .string(name)
    ].merging(extra) { $1 })
}

private func webClip(_ name: String) -> Item {
    Item(raw: ["webClipURL": .string("https://example.com"), "displayIdentifier": .string(name), "displayName": .string(name)])
}

private func folder(_ name: String, _ apps: [Item]) -> Item {
    Item(raw: ["displayName": .string(name), "listType": .string("folder"), "iconLists": .array([.array(apps.map(\.value))])])
}

private func installed(_ name: String, offloaded: Bool = false) -> InstalledApp {
    InstalledApp(bundleID: "com.example.\(name)", name: name, type: .user, isOffloaded: offloaded)
}

@Test func whatIsGoneFromThePhoneIsLeftOutOfAWrite() {
    let page = [app("Maps"), app("Gone"), webClip("Kept"), webClip("Removed"), folder("Tools", [app("Chess"), app("Lost"), webClip("Old")])]
    var layout = EditableLayout(Layout(dock: [app("Phone")], pages: [page]))
    // The phone still has one of the web clips; both have the same address.
    let current = Layout(dock: [], pages: [[folder("Any", [webClip("Kept")])]])
    let names = layout.prune(installed: [installed("Phone"), installed("Maps"), installed("Chess")], current: current)
    #expect(names == ["Gone", "Removed", "Lost", "Old"])
    let output = layout.output.layout
    #expect(output.dock == [app("Phone")])
    #expect(output.pages == [[app("Maps"), webClip("Kept"), folder("Tools", [app("Chess")])]])
}

@Test func appsAreWrittenInTheFormOfTheirInstallState() {
    let offloaded = Item.app("com.example.Chess", offloaded: true)
    var layout = EditableLayout(Layout(dock: [app("Maps")], pages: [[offloaded, app("Notes")]]))
    let names = layout.prune(installed: [installed("Maps", offloaded: true), installed("Chess"), installed("Notes")],
                             current: Layout(dock: [], pages: []))
    #expect(names.isEmpty)
    let output = layout.output.layout
    #expect(output.dock[0].raw["bundleIdentifier"] == nil)
    #expect(output.pages[0][0].raw["bundleIdentifier"] == .string("com.example.Chess"))
    #expect(output.pages[0][1] == app("Notes"))
}

@Test func aSafariWebAppStaysAsRead() {
    let webApp = app("Safari", ["displayIdentifier": .string("web-app-1"), "displayName": .string("Scores")])
    var layout = EditableLayout(Layout(dock: [], pages: [[webApp]]))
    #expect(layout.prune(installed: [installed("Safari", offloaded: true)], current: Layout(dock: [], pages: [])).isEmpty)
    #expect(layout.output.layout.pages == [[webApp]])
}

@Test func gapsAreComparedWithThePageAWriteContinues() {
    let first = [app("Maps"), app("Notes")], second = [app("Chess"), app("Mail"), app("Clock")]
    let old = Layout(dock: [], pages: [first, second]), new = Layout(dock: [], pages: [second, first])
    let oldPins = [["com.example.Notes": 5], ["com.example.Chess": 6, "com.example.Mail": 9]]
    let diff = LayoutDiff(from: old, to: new)
    // The pages swapped, and their gaps went with them.
    #expect(diff.pinChanges(from: (old, oldPins), to: (new, [oldPins[1], oldPins[0]]), columns: 4).isEmpty)
    #expect(diff.pinChanges(from: (old, oldPins), to: (new, [["com.example.Chess": 7, "com.example.Clock": 21], oldPins[0]]), columns: 4) == [
        "Put Chess on page 1, row 2, column 4",
        "Put Clock on page 1, row 6, column 2",
        "Put Mail back in line on page 1"
    ])
}

@Test func widgetsAndStacksBelongToTheirApps() {
    let widget = PlistValue.dict(["gridSize": .string("small"), "containerBundleIdentifier": .string("com.example.Chess")])
    #expect(widget.mentions(["com.example.Chess"]))
    #expect(PlistValue.dict(["elements": .array([.dict([:]), widget])]).mentions(["com.example.Chess"]))
    #expect(!widget.mentions(["com.example.Maps"]))
    #expect(!app("Chess").value.mentions(["com.example.Chess"]))
}
