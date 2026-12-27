import Foundation
import SQLite3
import Testing
@testable import Sator

private struct Phone {
    var id: String
    var build = "24A1"
    /// 2 is an iPhone, 1 an iPad.
    var platform = 2
    var apps: [String] = mine
    /// How many days ago the apps were opened.
    var days = Array(0..<28)
}

private let mine = (1...6).map { "com.example.App\($0)" }

private func little(_ value: some FixedWidthInteger) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
}

/// A file of the history as Biome writes it: a header, the records, and the index from the end.
private func file(_ phone: Phone) -> Data {
    var body: [UInt8] = [], index: [UInt8] = []
    for day in phone.days {
        for (i, app) in phone.apps.enumerated() {
            let date = Date.now.addingTimeInterval(-3600 - Double(day) * 86400 + Double(i)).timeIntervalSinceReferenceDate
            while body.count % 4 != 0 { body.append(0) }
            body += [UInt8](repeating: 0, count: 8) + [3 << 3, 1, 4 << 3 | 1] + little(date.bitPattern) + [6 << 3 | 2, UInt8(app.utf8.count)] + Array(app.utf8)
            index = little(Int32(body.count)) + little(Int32(1)) + little(Int64(0)) + index
        }
    }
    return Data(Array("SEGB".utf8) + little(Int32(phone.days.count * phone.apps.count)) + [UInt8](repeating: 0, count: 24) + body + index)
}

/// The history of phone "A" for its build and the apps on it, looked up among `phones` in a folder like Biome's.
private func history(_ phones: [Phone], build: String = "24A1", installed: [String] = mine) async throws -> [String: Int] {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder.appending(path: "sync"), withIntermediateDirectories: true)
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    let rows = phones.map { "INSERT INTO DevicePeer VALUES ('\($0.id)', '\($0.build)', \($0.platform));" }.joined()
    try #require(sqlite3_open(folder.appending(path: "sync/sync.db").path, &db) == SQLITE_OK)
    try #require(sqlite3_exec(db, "CREATE TABLE DevicePeer (device_identifier, model, platform);" + rows, nil, nil, nil) == SQLITE_OK)
    for phone in phones where !phone.days.isEmpty {
        let stream = folder.appending(path: "streams/restricted/App.InFocus/remote/\(phone.id)")
        try FileManager.default.createDirectory(at: stream, withIntermediateDirectories: true)
        try file(phone).write(to: stream.appending(path: "1"))
    }
    return try await AppUsage.history(build: build, installed: Set(installed), in: folder).opens
}

@Test func aPhonesOwnHistoryIsUsed() async throws {
    let other = Phone(id: "B", build: "24B2", apps: (1...6).map { "com.example.Other\($0)" })
    // An iPad doesn't count, whatever its build and apps.
    let pad = Phone(id: "C", platform: 1)
    #expect(try await history([Phone(id: "A"), other, pad]) == Dictionary(uniqueKeysWithValues: mine.map { ($0, 28) }))
}

@Test func aHistoryThatCouldBeAnotherPhonesIsRefused() async {
    await #expect(throws: AppUsage.Failure.otherPhone) { try await history([Phone(id: "A")], build: "24B2") }
    await #expect(throws: AppUsage.Failure.otherPhone) { try await history([Phone(id: "A")], build: "") }
    // Another iPhone with the build, even when its history can't be read.
    await #expect(throws: AppUsage.Failure.otherPhone) { try await history([Phone(id: "A"), Phone(id: "B", days: [])]) }
    // Another iPhone with the apps, whose build may not have synced yet.
    await #expect(throws: AppUsage.Failure.otherPhone) { try await history([Phone(id: "A"), Phone(id: "B", build: "24B2")]) }
    // An app opened today that isn't on the phone.
    await #expect(throws: AppUsage.Failure.otherPhone) { try await history([Phone(id: "A")], installed: Array(mine.dropLast())) }
}

@Test func aHistoryWithGapsIsRefused() async {
    await #expect(throws: AppUsage.Failure.incomplete) { try await history([Phone(id: "A", days: Array(0..<10) + Array(14..<28))]) }
    await #expect(throws: AppUsage.Failure.incomplete) { try await history([Phone(id: "A", days: Array(1..<28))]) }
}

@Test func aHistoryThatIsntHereOrCantBeReadIsRefused() async throws {
    let folder = temporaryFolder()
    await #expect(throws: AppUsage.Failure.notSynced) { try await AppUsage.history(build: "24A1", installed: Set(mine), in: folder) }
    let sync = folder.appending(path: "sync")
    try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    await #expect(throws: AppUsage.Failure.notSynced) { try await AppUsage.history(build: "24A1", installed: Set(mine), in: folder) }
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: sync.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sync.path) }
    await #expect(throws: AppUsage.Failure.needsFullDiskAccess) { try await AppUsage.history(build: "24A1", installed: Set(mine), in: folder) }
}
