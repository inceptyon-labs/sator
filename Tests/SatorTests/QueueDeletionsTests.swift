import Foundation
import LayoutEngine
import Testing
@testable import Sator

private func folder(_ names: String...) -> Item {
    Item(raw: ["displayName": .string("Folder"), "listType": .string("folder"),
               "iconLists": .array([.array(names.map { app($0).value })])])
}

/// Asks for every app that isn't used, on a phone where `opens` are the only ones that are.
@MainActor
private func queue(_ request: String, _ apps: [InstalledApp], opens: [String: Int] = [:], in model: AppModel) throws -> Draft {
    let draft = try #require(model.draft)
    try SmartArrange().queue(try #require(DeletionRequest(request)), from: apps, opens: opens, model: model, draft: draft)
    return draft
}

@MainActor
@Test func onlyUnusedAppsNothingProtectsAreQueued() async throws {
    let files = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: files) }
    let names = ["Chess", "Library", "Used", "Golf", "Queued", "IntoDock", "OutOfDock", "DockFolder", "PhoneDock", "Fresh"]
    let known = names.map { installed($0) } + [installed("Apple", type: .system)]
    let home = Layout(dock: [app("OutOfDock"), folder("DockFolder")],
                      pages: [["Chess", "Used", "Golf", "Queued", "IntoDock", "PhoneDock", "Fresh", "Unseen", "Apple"].map(app)])
    let model = try await model(in: files, editing: home)
    // The phone's dock changed after this draft was opened.
    _ = model.layouts.save(try Layout(dock: [app("PhoneDock")], pages: [[app("Chess")]]).iconState.binaryData(), udid: udid, source: "USB")
    // Fresh came after the first read, and Unseen after the last one.
    model.inbox.update(udid, installed: known.filter { $0.name != "Fresh" })
    model.inbox.update(udid, installed: known)
    let draft = try #require(model.draft)
    #expect(draft.edit { layout in
        try layout.move([id("OutOfDock", in: draft)], to: .end(.page(0)))
        try layout.move([id("DockFolder", in: draft)], to: .end(.page(0)))
        try layout.move([id("IntoDock", in: draft)], to: .end(.dock))
        try layout.move([id("Queued", in: draft)], to: .end(.toDelete))
    })

    // The phone lists Chess twice.
    let apps = known + [installed("Unseen"), installed("Chess")]
    _ = try queue("delete the apps I never use except Golf", apps, opens: ["com.example.Used": 3], in: model)
    #expect(draft.layout.toDelete.compactMap(\.appID).sorted() == ["Chess", "Library", "Queued"].map { "com.example.\($0)" })
}

@MainActor
@Test func nothingIsQueuedWithoutTheDockAsLastRead() async throws {
    let files = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: files) }
    let apps = [installed("Phone"), installed("Chess")]
    let model = try await model(in: files, editing: Layout(dock: [app("Phone")], pages: [[app("Chess")]]))
    model.inbox.update(udid, installed: apps)

    #expect(throws: (any Error).self) { try queue("delete the apps I never use", apps, in: model) }
    #expect(model.draft?.layout.toDelete.isEmpty == true)
}

@MainActor
@Test func anAppSatorStopsShowingIsNotReportedAsDeleted() {
    let files = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: files) }
    let inbox = NewAppInbox(file: files.appending(path: "inbox.plist"))
    inbox.update(udid, installed: [installed("Web"), installed("Chess"), installed("Golf")])
    let hidden = InstalledApp(bundleID: "com.example.Web", name: "Web", type: .system, isHidden: true)
    #expect(inbox.update(udid, installed: [hidden, installed("Chess")]).removed == ["com.example.Golf"])
}
