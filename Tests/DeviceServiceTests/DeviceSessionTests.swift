import Foundation
import IDeviceKit
import LayoutEngine
import Testing
@testable import DeviceService

private func app(_ name: String) -> Item {
    let id = "com.example.\(name)"
    return Item(raw: ["bundleIdentifier": .string(id), "displayIdentifier": .string(id), "displayName": .string(name)])
}

private func layout(_ names: String...) -> Layout {
    Layout(dock: [app("dock")], pages: [names.map(app)])
}

private struct Unplugged: Error {}

/// A phone that keeps a layout and a list of apps in memory. The session uses it only on its
/// own queue, and tests look at it only once the session has answered.
private final class FakePhone: DeviceLink, @unchecked Sendable {
    var shown: Layout
    var installed = ["dock", "a", "b", "c", "library"].map { "com.example.\($0)" }
    private(set) var writes: [PlistValue] = []
    /// What the phone shows after a write, or an error. By default it does as told.
    var onWrite: (_ phone: FakePhone, _ sent: Layout) throws -> Layout = { _, sent in sent }
    var onRead: (FakePhone) throws -> Void = { _ in }
    var onUninstall: (_ phone: FakePhone, _ bundleID: String) throws -> Void = { phone, id in
        phone.installed.removeAll { $0 == id }
    }

    init(_ shown: Layout) {
        self.shown = shown
    }

    func iconState() throws -> Data {
        try onRead(self)
        return try shown.iconState.binaryData()
    }

    func setIconState(_ payload: Data) throws {
        let payload = try PlistValue(propertyList: payload)
        writes.append(payload)
        let sent = try Layout(iconState: .array([payload["buttonBar"]!] + payload["iconLists"]!.array!))
        shown = try onWrite(self, sent)
    }

    func browseApps(options: Data) throws -> [Data] {
        try installed.map {
            try PlistValue.dict(["CFBundleIdentifier": .string($0), "ApplicationType": .string("User")]).binaryData()
        }
    }

    func uninstall(bundleID: String) throws { try onUninstall(self, bundleID) }
    func iconPNG(bundleID: String) throws -> Data { Data() }
    func wallpaperPNG() throws -> Data { Data() }
    func iconMetrics() throws -> Data { Data() }
    func lockdownValue(_ key: String) throws -> Data { Data() }
}

private let routes: [Route] = [.wifi(addresses: [])]

private func session(_ phone: FakePhone) -> DeviceSession {
    DeviceSession(udid: "UDID-1", pairings: PairingStore()) { _ in phone }
}

private func apply(_ target: Layout, reviewed: Layout, pins: [[String: Int]] = [], to phone: FakePhone) async throws -> ApplyResult {
    try await session(phone).apply(
        ApplyRequest(target: target, pins: pins, expected: reviewed, expectedPins: [], metrics: .phone), routes: routes)
}

@Test func applyWritesAndVerifies() async throws {
    let phone = FakePhone(layout("a", "b"))
    let result = try await apply(layout("b", "a"), reviewed: layout("a", "b"), to: phone)
    guard case .verified = result.outcome else { Issue.record("\(result.outcome)"); return }
    #expect(result.before.layout == layout("a", "b"))
    #expect(phone.shown == layout("b", "a"))
    #expect(phone.writes.count == 1)
    #expect(phone.writes[0]["ignored"] == .array([.string("com.example.c"), .string("com.example.library")]))
}

@Test func applyStopsWhenThePhoneChangedSinceTheReview() async {
    let phone = FakePhone(layout("a", "b", "c"))
    await #expect(throws: DeviceServiceError.self) {
        try await apply(layout("b", "a"), reviewed: layout("a", "b"), to: phone)
    }
    #expect(phone.writes.isEmpty)
}

@Test func applyReportsAWriteThatChangedNothing() async {
    let phone = FakePhone(layout("a", "b"))
    phone.onWrite = { _, _ in throw Unplugged() }
    await #expect(throws: Unplugged.self) {
        try await apply(layout("b", "a"), reviewed: layout("a", "b"), to: phone)
    }
    #expect(phone.shown == layout("a", "b"))
}

/// With no readback either, it says the write failed, not that the layout was sent.
@Test func applyReportsAFailedWriteThatCantBeReadBack() async throws {
    let phone = FakePhone(layout("a", "b"))
    phone.onWrite = { _, _ in throw Unplugged() }
    phone.onRead = { phone in if !phone.writes.isEmpty { throw Unplugged() } }
    let error = await #expect(throws: DeviceServiceError.self) {
        try await apply(layout("b", "a"), reviewed: layout("a", "b"), to: phone)
    }
    #expect(try #require(error).description.hasPrefix("Sending the layout failed (Unplugged()), and the device couldn't be read back"))
}

/// The write arrived but the answer didn't.
@Test func applyCountsAFailedWriteThatReadsBackAsSent() async throws {
    let phone = FakePhone(layout("a", "b"))
    phone.onWrite = { phone, sent in
        phone.shown = sent
        throw Unplugged()
    }
    let result = try await apply(layout("b", "a"), reviewed: layout("a", "b"), to: phone)
    guard case .verified = result.outcome else { Issue.record("\(result.outcome)"); return }
}

/// Reads don't show pins, so an unchanged readback proves nothing about them.
@Test func applyReportsAFailedWriteOfPinsAlone() async {
    let phone = FakePhone(layout("a", "b"))
    phone.onWrite = { _, _ in throw Unplugged() }
    await #expect(throws: Unplugged.self) {
        try await apply(layout("a", "b"), reviewed: layout("a", "b"), pins: [["com.example.b": 5]], to: phone)
    }
}

@Test func applyWritesTheBackupWhenTheReadbackDiffers() async throws {
    let phone = FakePhone(layout("a", "b"))
    phone.onWrite = { phone, sent in phone.writes.count == 1 ? layout("b", "c", "a") : sent }
    let result = try await apply(layout("b", "a"), reviewed: layout("a", "b"), to: phone)
    guard case .rolledBack(let wrong) = result.outcome else { Issue.record("\(result.outcome)"); return }
    #expect(wrong == layout("b", "c", "a"))
    #expect(phone.shown == layout("a", "b"))
    #expect(phone.writes.count == 2)
    #expect(phone.writes[1]["ignored"] == .array([.string("com.example.c"), .string("com.example.library")]))
}

@Test func applyReportsARollbackThatFailed() async throws {
    let wrong = layout("b", "c", "a")
    let unwritable = FakePhone(layout("a", "b"))
    unwritable.onWrite = { phone, _ in
        guard phone.writes.count == 1 else { throw Unplugged() }
        return wrong
    }
    let unreadable = FakePhone(layout("a", "b"))
    unreadable.onWrite = { _, _ in wrong }
    unreadable.onRead = { phone in if phone.writes.count > 1 { throw Unplugged() } }
    for phone in [unwritable, unreadable] {
        let result = try await apply(layout("b", "a"), reviewed: layout("a", "b"), to: phone)
        guard case .rollbackFailed(let last) = result.outcome else { Issue.record("\(result.outcome)"); return }
        #expect(last == wrong)
        #expect(result.after.layout == wrong)
    }
}

@Test func uninstallCountsAnAppThatIsAlreadyGone() async throws {
    let phone = FakePhone(layout("a", "b"))
    phone.onUninstall = { phone, id in
        phone.installed.removeAll { $0 == id }
        throw Unplugged()
    }
    try await session(phone).uninstall("com.example.b", routes: routes)
    #expect(!phone.installed.contains("com.example.b"))
}

@Test func uninstallReportsAnAppThatIsStillThere() async {
    let phone = FakePhone(layout("a", "b"))
    phone.onUninstall = { _, _ in throw Unplugged() }
    await #expect(throws: Unplugged.self) {
        try await session(phone).uninstall("com.example.b", routes: routes)
    }
}

@Test func aFailedIdentityCheckIsReportedOverALaterRoutesError() async {
    let session = DeviceSession(udid: "UDID-1", pairings: PairingStore()) { route in
        guard case .usbmux = route else { throw Unplugged() }
        throw IDeviceError("lockdown session", code: 103, subCode: 8, message: "")
    }
    let sync = Route.usbmux(UsbmuxDevice(udid: "UDID-1", muxID: 1, link: .network))
    let error = await #expect(throws: DeviceServiceError.self) { try await session.readLayout(routes: routes + [sync]) }
    #expect(error?.description.contains("couldn't prove it's this device") == true)
}

/// Lockdown refuses to start a service with its own word for it, which arrives as an unknown error.
@Test func aLockedDeviceIsReportedAsLocked() async {
    let session = DeviceSession(udid: "UDID-1", pairings: PairingStore()) { _ in
        throw IDeviceError("SpringBoard connect", code: 15, message: "UnknownErrorType(\"PasswordProtected\")")
    }
    let error = await #expect(throws: DeviceServiceError.self) { try await session.readLayout(routes: routes) }
    #expect(error?.description == "The device is locked. Unlock it and try again.")
}
