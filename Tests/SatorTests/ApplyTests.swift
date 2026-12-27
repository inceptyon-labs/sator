import Foundation
import LayoutEngine
import Testing
@testable import DeviceService
@testable import Sator

/// Stands in for a phone: answers with what it's given, and keeps what it was asked to do, in order.
@MainActor
private final class FakePhone: ApplyDevices {
    var layout: Layout
    var apps: [InstalledApp]
    /// How a write goes; nil when the connection fails.
    var outcome: ApplyResult.Outcome? = .verified
    var refusesToDelete: Set<String> = []
    private(set) var done: [String] = []

    init(_ layout: Layout, apps: [InstalledApp]) {
        self.layout = layout
        self.apps = apps
    }

    func readLayout(_ udid: String) async throws -> LayoutRead {
        LayoutRead(layout: layout, data: try layout.iconState.binaryData(), transport: .usb, connectTime: nil, readTime: .zero)
    }

    func installedApps(_ udid: String) async throws -> [InstalledApp] { apps }

    func apply(_ udid: String, _ request: ApplyRequest) async throws -> ApplyResult {
        done.append("write")
        guard let outcome else { throw DeviceServiceError("The connection failed.") }
        let before = try await readLayout(udid)
        if case .verified = outcome { layout = request.target }
        return ApplyResult(outcome: outcome, before: before, after: try await readLayout(udid), writeTime: .zero)
    }

    func uninstall(_ udid: String, bundleID: String) async throws {
        done.append("delete \(bundleID)")
        if refusesToDelete.contains(bundleID) { throw DeviceServiceError("The device refused.") }
        apps.removeAll { $0.bundleID == bundleID }
    }
}

private let home = Layout(dock: [app("Phone")], pages: [[app("Maps"), app("Chess"), app("Notes")]])
private let apps = ["Phone", "Maps", "Chess", "Notes", "Golf"].map { installed($0) }

/// Makes the list of changes for the open draft, confirms it, and waits for the end.
@MainActor
private func apply(_ model: AppModel, to phone: FakePhone) async throws -> ApplySession {
    let workflow = ApplyWorkflow(devices: phone, model: model)
    let session = ApplySession(udid: udid, source: .draft(try #require(model.draft)))
    session.phase = .ready(try await workflow.plan(for: session))
    workflow.confirm(session)
    while case .applying = session.phase { try await Task.sleep(for: .milliseconds(2)) }
    return session
}

@MainActor
private func deletions(_ session: ApplySession) throws -> [Deletion] {
    guard case .done(_, _, _, let deletions) = session.phase else {
        Issue.record("Apply didn't finish: \(session.phase)")
        return []
    }
    return deletions
}

@MainActor
@Test func appsAreDeletedAfterTheLayoutReadsBackAsSent() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(in: folder, editing: home, installed: apps), phone = FakePhone(home, apps: apps)
    let draft = try #require(model.draft)
    #expect(model.deleteApps([id("Chess", in: draft)], draft: draft))

    let session = try await apply(model, to: phone)
    #expect(phone.done == ["write", "delete com.example.Chess"])
    #expect(phone.layout.pages == [[app("Maps"), app("Notes")]])
    #expect(try deletions(session) == [Deletion(bundleID: "com.example.Chess", name: "Chess")])
    #expect(model.draft == nil)
    #expect(model.layouts.history[udid]?.map(\.source) == ["Applied", "USB"])
}

@MainActor
@Test func appsAreDeletedWithoutAWriteWhenTheLayoutStays() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(in: folder, editing: home, installed: apps), phone = FakePhone(home, apps: apps)
    #expect(model.deleteLibraryApps(["com.example.Golf"], draft: try #require(model.draft)))

    let session = try await apply(model, to: phone)
    #expect(phone.done == ["delete com.example.Golf"])
    #expect(try deletions(session).map(\.failure) == [nil])
    #expect(model.draft == nil)
}

@MainActor
@Test(arguments: [ApplyResult.Outcome.rolledBack(home), .rollbackFailed(home)])
func nothingIsDeletedWhenTheLayoutDidntGoThrough(_ outcome: ApplyResult.Outcome) async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(in: folder, editing: home, installed: apps), phone = FakePhone(home, apps: apps)
    phone.outcome = outcome
    let draft = try #require(model.draft)
    model.deleteApps([id("Chess", in: draft)], draft: draft)

    let session = try await apply(model, to: phone)
    #expect(phone.done == ["write"])
    #expect(try deletions(session).map(\.failure) == ["The layout didn't go through, so it wasn't deleted."])
    #expect(model.draft === draft)
    #expect(names(draft.layout.toDelete) == ["Chess"])
}

@MainActor
@Test func nothingIsDeletedWhenTheWriteFails() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(in: folder, editing: home, installed: apps), phone = FakePhone(home, apps: apps)
    phone.outcome = nil
    let draft = try #require(model.draft)
    model.deleteApps([id("Chess", in: draft)], draft: draft)

    let session = try await apply(model, to: phone)
    #expect(phone.done == ["write"])
    guard case .failed(let problem) = session.phase else { return #expect(Bool(false), "\(session.phase)") }
    #expect(problem.message == "The connection failed.")
    #expect(model.draft === draft)
}

@MainActor
@Test func aFailedDeletionStopsTheRestAndTheyStayInToDelete() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(in: folder, editing: home, installed: apps), phone = FakePhone(home, apps: apps)
    phone.refusesToDelete = ["com.example.Chess"]
    let draft = try #require(model.draft)
    model.deleteApps(["Maps", "Chess", "Notes"].map { id($0, in: draft) }, draft: draft)

    let session = try await apply(model, to: phone)
    #expect(phone.done == ["write", "delete com.example.Maps", "delete com.example.Chess"])
    #expect(try deletions(session).map(\.failure) == [nil, "The device refused.", "Not tried, since deleting Chess failed."])
    // The write closed the draft, so a new one of the new layout holds them.
    let next = try #require(model.draft)
    #expect(next !== draft)
    #expect(next.layout.toDelete.map(\.appID) == ["com.example.Chess", "com.example.Notes"])
}

@MainActor
@Test func aListMadeBeforeAnEditIsntApplied() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(in: folder, editing: home, installed: apps), phone = FakePhone(home, apps: apps)
    let draft = try #require(model.draft)
    model.deleteApps([id("Chess", in: draft)], draft: draft)
    let workflow = ApplyWorkflow(devices: phone, model: model)
    let session = ApplySession(udid: udid, source: .draft(draft))
    session.phase = .ready(try await workflow.plan(for: session))

    draft.undo()
    workflow.confirm(session)
    guard case .failed = session.phase else { return #expect(Bool(false), "\(session.phase)") }
    #expect(phone.done.isEmpty)
}

@MainActor
@Test func thePlanLeavesOutWhatIsGoneAndDeletesOnlyTheUsersApps() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await model(in: folder, editing: home, installed: apps)
    let draft = try #require(model.draft)
    model.deleteApps([id("Chess", in: draft)], draft: draft)
    let session = ApplySession(udid: udid, source: .draft(draft))
    // Notes was deleted on the phone since, and so was Chess.
    let phone = FakePhone(Layout(dock: home.dock, pages: [[app("Maps")]]), apps: ["Phone", "Maps", "Golf"].map { installed($0) })
    let workflow = ApplyWorkflow(devices: phone, model: model)
    let plan = try await workflow.plan(for: session)
    #expect(plan.leftOut == ["Notes"])
    #expect(plan.deleting.isEmpty)
    #expect(plan.phoneChanged)
    #expect(plan.isEmpty)

    phone.apps.append(installed("Chess", type: .system))
    await #expect(throws: DeviceServiceError.self) { try await workflow.plan(for: session) }
    #expect(phone.done.isEmpty)
}

@MainActor
@Test func applyingNeedsALicenseButUndoingTheLastWriteDoesnt() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let license = License(isRequired: true, server: FakeLicenseServer(), storage: FakeReceiptStorage())
    let model = try await model(in: folder, editing: home, installed: apps, license: license)
    let phone = FakePhone(home, apps: apps)
    model.deleteApps([id("Chess", in: try #require(model.draft))], draft: try #require(model.draft))

    let locked = try await apply(model, to: phone)
    guard case .ready = locked.phase else { return #expect(Bool(false), "\(locked.phase)") }
    #expect(phone.done.isEmpty)

    await license.activate("SATOR-1")
    _ = try await apply(model, to: phone)
    #expect(phone.done == ["write", "delete com.example.Chess"])

    await license.deactivate()
    let history = try #require(model.layouts.history[udid])
    #expect(history.map(\.source) == ["Applied", "USB"])
    #expect(history.map { model.canApply(ApplySession(udid: udid, source: .restore($0))) } == [false, true])
}
