import Foundation
import LayoutEngine
import Testing
@testable import Store

private func layoutData(_ apps: [String]) throws -> Data {
    let items = apps.map { PlistValue.dict(["bundleIdentifier": .string($0), "displayName": .string($0)]) }
    return try PlistValue.array([.array([]), .array(items)]).binaryData()
}

@MainActor
@Test func repeatReadsAddNothingButReturningToALayoutDoes() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try SnapshotStore(folder: folder)
    let a = try layoutData(["Maps", "Notes"])
    let b = try layoutData(["Notes", "Maps"])

    #expect(try store.add(a, udid: "0000-1", source: "USB", date: Date(timeIntervalSince1970: 1)) != nil)
    #expect(try store.add(a, udid: "0000-1", source: "Wi-Fi", date: Date(timeIntervalSince1970: 2)) == nil)
    #expect(try store.add(b, udid: "0000-1", source: "Wi-Fi", date: Date(timeIntervalSince1970: 3)) != nil)
    #expect(try store.add(a, udid: "0000-1", source: "Wi-Fi", date: Date(timeIntervalSince1970: 4)) != nil)
    #expect(try store.add(a, udid: "0000-2", source: "USB", date: Date(timeIntervalSince1970: 5)) != nil)

    #expect(throws: LayoutError.self) { try store.add(a, udid: "../escape", source: "Imported") }

    let reopened = try SnapshotStore(folder: folder)
    let history = try reopened.snapshots("0000-1")
    #expect(history.map(\.date.timeIntervalSince1970) == [4, 3, 1])
    #expect(try reopened.data(of: history[0]) == a)
    #expect(try reopened.udids() == ["0000-1", "0000-2"])
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Snapshots/0000-1").path)
    #expect(files.count == 2)
}

@MainActor
@Test func anAppUpdateReplacesTheLatestSnapshotsData() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try SnapshotStore(folder: folder)
    func data(version: String) throws -> Data {
        try PlistValue.array([.array([]), .array([.dict(["bundleIdentifier": .string("Maps"), "bundleVersion": .string(version)])])])
            .binaryData()
    }
    let first = try #require(try store.add(data(version: "1"), udid: "0000-1", source: "USB", date: Date(timeIntervalSince1970: 1)))
    #expect(try store.add(data(version: "2"), udid: "0000-1", source: "Wi-Fi", date: Date(timeIntervalSince1970: 2)) == nil)
    #expect(try store.snapshots("0000-1").count == 1)
    #expect(try store.layout(of: first).pages[0][0].raw["bundleVersion"] == .string("2"))
}

@MainActor
@Test func gapsAreSavedWithTheirSnapshotAndKeptByLaterReads() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try SnapshotStore(folder: folder)
    let page = PlistValue.array(["Maps", "Notes"].map { .dict(["bundleIdentifier": .string($0)]) })
    let other = PlistValue.array([.dict(["bundleIdentifier": .string("Clock")])])
    let two = try PlistValue.array([.array([]), page, other]).binaryData()
    let changed = try PlistValue.array([.array([]), page, .array([.dict(["bundleIdentifier": .string("Weather")])])]).binaryData()

    let before = try #require(try store.add(two, udid: "0000-1", source: "USB", date: Date(timeIntervalSince1970: 1)))
    // A write that only places a gap reads back the same, and is still its own snapshot.
    let gapped = try #require(try store.add(two, udid: "0000-1", source: "Applied", date: Date(timeIntervalSince1970: 2),
                                            pins: [["Notes": 5]]))
    #expect(try store.pins(of: before) == [[:], [:]])
    #expect(try store.pins(of: gapped) == [["Notes": 5], [:]])
    // A read of the same layout adds nothing; one that changes another page keeps the gap.
    #expect(try store.add(two, udid: "0000-1", source: "USB", date: Date(timeIntervalSince1970: 3)) == nil)
    let read = try #require(try store.add(changed, udid: "0000-1", source: "USB", date: Date(timeIntervalSince1970: 4)))
    #expect(try store.pins(of: read) == [["Notes": 5], [:]])
    // The gap stays with its page when another page comes before it.
    let swapped = try PlistValue.array([.array([]), other, page]).binaryData()
    let moved = try #require(try store.add(swapped, udid: "0000-1", source: "USB", date: Date(timeIntervalSince1970: 5)))
    #expect(try store.pins(of: moved) == [[:], ["Notes": 5]])
    // A write that closes the gap reads back the same, and is saved too.
    let closed = try #require(try store.add(swapped, udid: "0000-1", source: "Restored", date: Date(timeIntervalSince1970: 6),
                                            pins: []))
    #expect(try store.pins(of: closed) == [[:], [:]])
    let reopened = try SnapshotStore(folder: folder)
    #expect(try reopened.pins(of: reopened.snapshots("0000-1")[1]) == [[:], ["Notes": 5]])
}

@MainActor
@Test func importsLeaveThePhonesGapsAlone() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try SnapshotStore(folder: folder)
    let a = try layoutData(["Maps", "Notes"])
    let b = try layoutData(["Notes", "Maps"])

    try #require(try store.add(a, udid: "0000-1", source: "Applied", date: Date(timeIntervalSince1970: 1), pins: [["Notes": 5]]))
    // A file of the same layout adds nothing; another layout is saved, without gaps.
    #expect(try store.add(a, udid: "0000-1", source: "Imported", date: Date(timeIntervalSince1970: 2), imported: true) == nil)
    let file = try #require(try store.add(b, udid: "0000-1", source: "Imported", date: Date(timeIntervalSince1970: 3), imported: true))
    #expect(try store.pins(of: file) == [[:]])
    // The same layout from a file that names its device is saved over one that doesn't.
    #expect(try store.add(b, udid: "0000-1", source: "Imported, device unknown", date: Date(timeIntervalSince1970: 3.5),
                          imported: true) != nil)
    // The next read is saved after them, with the gaps the phone had.
    let read = try #require(try store.add(a, udid: "0000-1", source: "USB", date: Date(timeIntervalSince1970: 4)))
    #expect(try store.pins(of: read) == [["Notes": 5]])
    let reopened = try SnapshotStore(folder: folder)
    #expect(try reopened.snapshots("0000-1").map(\.imported) == [false, true, true, false])
}

@MainActor
@Test func aReadMendsTheLatestSnapshotsDamagedFile() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let data = try layoutData(["Maps", "Notes"])
    let saved = try #require(try SnapshotStore(folder: folder).add(data, udid: "0000-1", source: "USB"))
    try Data("damaged".utf8).write(to: folder.appending(path: "Snapshots/0000-1/\(saved.contentHash).plist"))

    let store = try SnapshotStore(folder: folder)
    #expect(try store.add(data, udid: "0000-1", source: "USB") == nil)
    let reopened = try SnapshotStore(folder: folder)
    #expect(try reopened.snapshots("0000-1").map { try reopened.data(of: $0) } == [data])
}
