import Foundation
import Testing
@testable import Sator

/// Stands in for Polar: gives out activations, and answers checks with `failure` when it's set.
actor FakeLicenseServer: LicenseServer {
    var failure: LicenseError?
    private(set) var active: Set<String> = []

    func fail(with failure: LicenseError?) { self.failure = failure }

    func activate(key: String, macName: String) async throws -> LicenseActivation {
        if let failure { throw failure }
        active.insert("mac-1")
        return LicenseActivation(id: "mac-1", email: "buyer@example.com")
    }

    func validate(key: String, activationID: String) async throws {
        if let failure { throw failure }
    }

    func deactivate(key: String, activationID: String) async throws {
        if let failure { throw failure }
        active.remove(activationID)
    }
}

/// Stands in for the Keychain.
actor FakeReceiptStorage: ReceiptStorage {
    private struct Full: Error {}
    private let isFull: Bool
    private(set) var data: Data?

    init(isFull: Bool = false) { self.isFull = isFull }

    func load() -> Data? { data }
    func save(_ data: Data) throws {
        if isFull { throw Full() }
        self.data = data
    }
    func delete() { data = nil }
}

@MainActor
@Test func anActivatedLicenseIsKeptForTheNextLaunch() async {
    let server = FakeLicenseServer(), storage = FakeReceiptStorage()
    let license = License(isRequired: true, server: server, storage: storage)
    #expect(!license.unlocksApply)
    await license.activate("  SATOR-1\n")
    #expect(license.unlocksApply)
    #expect(license.receipt?.key == "SATOR-1")

    let next = License(isRequired: true, server: server, storage: storage)
    await next.load()
    #expect(next.receipt?.activationID == "mac-1")
    #expect(next.unlocksApply)
}

@MainActor
@Test(arguments: [LicenseError.unreachable, .server(404), .server(500)])
func aLicenseStaysWhenPolarCantBeAsked(_ failure: LicenseError) async {
    let server = FakeLicenseServer()
    let license = License(isRequired: true, server: server, storage: FakeReceiptStorage())
    await license.activate("SATOR-1")
    await server.fail(with: failure)
    await license.check()
    #expect(license.unlocksApply)
    // This Mac would still count, so it isn't given up either.
    await license.deactivate()
    #expect(license.unlocksApply)
    #expect(license.problem != nil)
}

@MainActor
@Test func aRefundedLicenseEnds() async {
    let server = FakeLicenseServer(), storage = FakeReceiptStorage()
    let license = License(isRequired: true, server: server, storage: storage)
    await license.activate("SATOR-1")
    await server.fail(with: .notFound)
    await license.check()
    #expect(!license.unlocksApply)
    #expect(await storage.data == nil)
}

@MainActor
@Test func aLicenseThatCantBeSavedDoesntUseUpAMac() async {
    let server = FakeLicenseServer()
    let license = License(isRequired: true, server: server, storage: FakeReceiptStorage(isFull: true))
    await license.activate("SATOR-1")
    #expect(!license.unlocksApply)
    #expect(await server.active.isEmpty)
}

/// Bodies as Polar sends them: a key it doesn't know, and an API version it removed.
@Test func onlyAnUnknownKeyCountsAsNotFound() {
    #expect(Polar.failure(404, Data(#"{"error":"ResourceNotFound","detail":"Not found"}"#.utf8)) == .notFound)
    #expect(Polar.failure(404, Data(#"{"detail":"Not Found"}"#.utf8)) == .server(404))
    #expect(Polar.failure(403, Data(#"{"error":"NotPermitted","detail":""}"#.utf8)) == .notPermitted)
    #expect(Polar.failure(502, Data("<html>".utf8)) == .server(502))
}
