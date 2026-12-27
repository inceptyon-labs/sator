import Foundation
import Testing
@testable import LayoutEngine

/// Fixture: an iPhone layout read over Wi-Fi (2026-12-12), with
/// third-party bundle ids, app names, folder names and web clip URLs replaced.
private func fixtureData() throws -> Data {
    let url = try #require(Bundle.module.url(forResource: "iphone-layout", withExtension: "plist",
                                             subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Test func valuesRoundTripUnchanged() throws {
    let data = try fixtureData()
    let original = try PropertyListSerialization.propertyList(from: data, format: nil) as AnyObject
    let value = try PlistValue(propertyList: data)
    let rewritten = try PropertyListSerialization.propertyList(from: value.binaryData(), format: nil)
    #expect(original.isEqual(rewritten))
    #expect(try PlistValue(propertyList: value.binaryData()) == value)
}

@Test func parsedLayoutWritesBackAsRead() throws {
    let value = try PlistValue(propertyList: fixtureData())
    let layout = try Layout(iconState: value)
    #expect(layout.iconState == value)
}

@Test func classifiesEveryItem() throws {
    let layout = try Layout(iconState: fixtureData())
    let summary = layout.summary
    #expect(summary.dockCount == 4)
    #expect(summary.pageCounts == [17, 22, 15, 13, 8, 13, 8, 6, 10, 3, 3])
    #expect(summary.folders == 9)
    #expect(summary.widgets == 1)
    #expect(summary.webClips == 2)
    #expect(summary.offloadedApps == 11)
    #expect(summary.unknown == 0)
}

@Test func widgetIsNotAFolder() throws {
    let layout = try Layout(iconState: fixtureData())
    let first = try #require(layout.pages.first?.first)
    #expect(first.kind == .widget(identifier: "com.apple.CalendarWidget.CalendarUpNextWidget", size: "medium"))
}

@Test func appsInFoldersCountAsPlaced() throws {
    let layout = try Layout(iconState: fixtureData())
    let firstInFolder = layout.pages.joined().lazy.compactMap { item -> String? in
        guard case .folder(let pages) = item.kind, case .app(let id)? = pages.first?.first?.kind else { return nil }
        return id
    }.first
    let inFolder = try #require(firstInFolder)
    let installed = [inFolder, "com.example.librarybound"].map { InstalledApp(bundleID: $0, name: nil, type: .user) }
    #expect(layout.writePayload(installed: installed)["ignored"] == .array([.string("com.example.librarybound")]))
}

@Test func integersAboveInt64KeepTheirValue() throws {
    let data = try PropertyListSerialization.data(
        fromPropertyList: ["big": NSNumber(value: UInt64.max), "small": NSNumber(value: -1)], format: .binary, options: 0)
    let value = try PlistValue(propertyList: data)
    #expect(value["big"] == .uint(UInt64.max))
    #expect(value["small"] == .int(-1))
    #expect(try PlistValue(propertyList: value.binaryData()) == value)
}

@Test func writePayloadIgnoresEveryInstalledAppNotPlaced() throws {
    let layout = try Layout(iconState: fixtureData())
    let shown = layout.visibleAppIDs
    #expect(shown.contains("com.apple.camera"))
    #expect(!shown.contains("com.apple.mobilecal.CalendarWidgetExtension"))

    let installed = shown.map { InstalledApp(bundleID: $0, name: nil, type: .user) } + [
        InstalledApp(bundleID: "com.example.librarybound", name: nil, type: .user),
        InstalledApp(bundleID: "com.example.offloaded", name: nil, type: .user, isOffloaded: true),
        InstalledApp(bundleID: "com.apple.tips", name: nil, type: .system),
        InstalledApp(bundleID: "com.example.hidden-service", name: nil, type: .other)
    ]
    let payload = layout.writePayload(installed: installed)
    let state = try #require(layout.iconState.array)

    #expect(payload["buttonBar"] == state[0])
    #expect(payload["iconLists"] == .array(Array(state.dropFirst())))
    #expect(payload["ignored"] == .array([
        .string("com.apple.tips"), .string("com.example.librarybound"), .string("com.example.offloaded")
    ]))
}

@Test func hiddenPartsOfIOSStayOutOfTheLibraryButAreIgnoredInWrites() throws {
    func app(_ id: String, _ more: [String: PlistValue] = [:]) throws -> InstalledApp {
        try #require(InstalledApp(.dict(["CFBundleIdentifier": .string(id), "ApplicationType": .string("System")].merging(more) { $1 })))
    }
    let hidden = [try app("com.apple.webapp"), try app("com.apple.Posters.ImagePlaygroundPosterApp"),
                  try app("com.apple.sidecar", ["SBIconVisibilityDefaultVisible": .bool(false)]),
                  try app("com.apple.InCallService", ["SBAppTags": .array([.string("hidden")])])]
    #expect(hidden.filter(\.isShownInLibrary).isEmpty)
    let tips = try app("com.apple.tips")
    #expect(tips.isShownInLibrary)
    let ignored = try Layout(iconState: fixtureData()).writePayload(installed: hidden)["ignored"]?.array
    #expect(ignored?.count == hidden.count)
}

/// The metrics a 12.9-inch iPad Pro reports.
private let padMetrics = HomeScreenMetrics(.dict([
    "homeScreenIconColumns": .int(5), "homeScreenIconRows": .int(6), "homeScreenIconWidth": .int(68),
    "homeScreenWidth": .int(1024), "homeScreenHeight": .int(1366)
]))

private func widget(_ size: String, _ more: [String: PlistValue] = [:]) throws -> Item {
    try Item(.dict(["gridSize": .string(size), "iconType": .string("custom")].merging(more) { $1 }))
}

@Test func iPadWidgetsCoverHalfTheCellsEachWay() throws {
    #expect(padMetrics.isPad)
    #expect(padMetrics.columns == 4)
    #expect(!HomeScreenMetrics.phone.isPad)
    let sizes = ["small", "medium", "large", "extraLarge"]
    #expect(try sizes.map { try widget($0).span(on: padMetrics) } == [
        Span(columns: 1, rows: 1), Span(columns: 2, rows: 1), Span(columns: 2, rows: 2), Span(columns: 4, rows: 2)
    ])
    #expect(try widget("small").span(on: .phone) == Span(columns: 2, rows: 2))
}

/// The first page of an iPad, as its own picture shows it: a medium widget that doesn't fit
/// beside the last app starts the next row.
@Test func iPadPageFillsAsOnTheDevice() throws {
    let app = Span(columns: 1, rows: 1)
    let spans = try [widget("small").span(on: padMetrics), app, app, app, app, app, app,
                     widget("small").span(on: padMetrics), app, app, app, widget("medium").span(on: padMetrics)]
    let cells = placeOnGrid(spans, columns: padMetrics.columns)
    #expect(cells[7] == Cell(column: 3, row: 1))
    #expect(cells[11] == Cell(column: 0, row: 3))
}

@Test func aSecondCopyOfAnAppIsAnApp() throws {
    let named = try Item(.dict(["bundleIdentifier": .string("com.example.game"), "displayIdentifier": .string("com.example.game"),
                                "displayName": .string("Game")]))
    let copy = try Item(.dict(["bundleIdentifier": .string("com.example.game"), "displayIdentifier": .string("1D1BF581"),
                               "iconLists": .array([]), "iconType": .string("app")]))
    #expect(copy.kind == .app("com.example.game"))
    #expect(copy.inInstallForm(offloaded: true) == copy)
    let layout = Layout(dock: [], pages: [[named, copy]])
    #expect(layout.summary.apps == 2)
    #expect(layout.summary.widgets == 0)
    #expect(layout.title(of: copy, appNames: layout.appNames) == "Game")
}

@Test func aStackIsNamedForTheWidgetItShows() throws {
    func element(_ id: String, _ app: String, _ widget: String) -> PlistValue {
        .dict(["uniqueIdentifier": .string(id), "containerBundleIdentifier": .string(app), "widgetIdentifier": .string(widget)])
    }
    let stack = try widget("small", [
        "elements": .array([element("A", "com.example.power", "PowerLevelWidget"), element("B", "com.example.clock", "com.example.clock.datetime")]),
        "userSelectedElementIdentifier": .string("B")
    ])
    let layout = Layout(dock: [], pages: [[stack]])
    #expect(stack.widgetAppID == "com.example.clock")
    #expect(layout.title(of: stack, appNames: ["com.example.clock": "Clock"]) == "Clock")
}
