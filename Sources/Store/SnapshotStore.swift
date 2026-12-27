import CryptoKit
import Foundation
import LayoutEngine
import SwiftData

/// One saved layout of one device.
@Model
public final class Snapshot {
    public var udid: String
    /// SHA-256 of the layout file, which is named after it.
    public var contentHash: String
    public var date: Date
    /// How it got here: a transport ("USB", "Wi-Fi sync", "Wi-Fi"), or "Imported".
    public var source: String
    /// Gaps on the phone with this layout, a binary plist of [[SpringBoard id: cell number]] per
    /// page. A read doesn't show them, so they come from the write. Nil when there are none.
    public var pinData: Data?
    /// Imported from a file rather than read from the phone or written to it, so it says
    /// nothing about the phone's gaps.
    public var imported: Bool = false

    var pins: [[String: Int]] {
        pinData.flatMap { try? PropertyListDecoder().decode([[String: Int]].self, from: $0) } ?? []
    }

    init(udid: String, contentHash: String, date: Date, source: String) {
        self.udid = udid
        self.contentHash = contentHash
        self.date = date
        self.source = source
    }
}

/// Every layout read or imported, per device. Each layout is a binary plist named by its
/// content hash; SwiftData keeps the index, and the gaps. A layout equal to the device's latest,
/// gaps included, isn't saved again, so repeat reads add nothing. An import is saved apart from
/// what the phone showed: reads keep the gaps the phone had, and always follow an import.
@MainActor
public final class SnapshotStore {
    private let folder: URL
    private let context: ModelContext
    private var layouts: [String: Layout] = [:]

    /// `folder` holds the snapshot files and the index.
    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(url: folder.appending(path: "Index.store"))
        context = ModelContext(try ModelContainer(for: Snapshot.self, configurations: configuration))
    }

    /// Saves a layout unless it equals the device's latest snapshot, gaps included. `pins` are
    /// the gaps a write placed, per page. Leave them out for a read: pages that still read as they
    /// did on the phone last keep its gaps. An import has no gaps, and one of the latest's layout
    /// adds nothing, unless the latest was imported from another kind of file.
    /// Returns the new snapshot, or nil when nothing changed.
    @discardableResult
    public func add(_ data: Data, udid: String, source: String, date: Date = .now,
                    pins: [[String: Int]]? = nil, imported: Bool = false) throws -> Snapshot? {
        guard isValidUDID(udid) else { throw LayoutError("not a UDID: \(udid)") }
        let layout = try Layout(iconState: data)
        let hash = Self.hash(data)
        let latest = try latest(udid)
        // An unreadable latest file can't be compared, so the layout is saved.
        let previous = try latest.flatMap { try mendedLayout(of: $0, with: data, hash) }
        let phone = try latestFromPhone(udid, latest: latest)
        let pins = imported ? Self.fitted([], to: layout)
            : Self.fitted(pins ?? carried(from: phone, to: layout), to: layout)
        if let latest, let previous, previous == layout,
           imported ? !(latest.imported && latest.source != source) : Self.isFromPhone(latest, of: previous, with: pins) {
            return nil
        }
        try write(data, udid, hash)
        // An app update isn't a change to the layout, but its items are kept as read, so the
        // latest snapshot takes the new data.
        if let latest, let previous, !imported, previous.differsOnlyInAppVersions(from: layout),
           Self.isFromPhone(latest, of: previous, with: pins) {
            try replaceData(of: latest, with: layout, hash)
            return nil
        }
        let snapshot = Snapshot(udid: udid, contentHash: hash, date: date, source: source)
        snapshot.imported = imported
        try insert(snapshot, layout, pins)
        return snapshot
    }

    /// Whether a snapshot of `layout` came from the phone, with these gaps.
    private static func isFromPhone(_ snapshot: Snapshot, of layout: Layout, with pins: [[String: Int]]) -> Bool {
        !snapshot.imported && fitted(snapshot.pins, to: layout) == pins
    }

    /// A snapshot's layout, or nil when its file can't be read. A damaged file is written again
    /// when `data` is what it held.
    private func mendedLayout(of snapshot: Snapshot, with data: Data, _ hash: String) throws -> Layout? {
        if snapshot.contentHash == hash { try write(data, snapshot.udid, hash) }
        return try? layout(of: snapshot)
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Writes a layout file unless it's there already and undamaged.
    private func write(_ data: Data, _ udid: String, _ hash: String) throws {
        let url = file(udid, hash)
        guard (try? Data(contentsOf: url)) != data else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func insert(_ snapshot: Snapshot, _ layout: Layout, _ pins: [[String: Int]]) throws {
        if pins.contains(where: { !$0.isEmpty }) {
            snapshot.pinData = try PropertyListEncoder().encode(pins)
        }
        context.insert(snapshot)
        try save()
        layouts[snapshot.contentHash] = layout
    }

    /// Points a snapshot at another layout file, and deletes its old one if no other snapshot uses it.
    private func replaceData(of snapshot: Snapshot, with layout: Layout, _ hash: String) throws {
        let old = snapshot.contentHash
        let udid = snapshot.udid
        snapshot.contentHash = hash
        try save()
        layouts[hash] = layout
        let others = try context.fetchCount(FetchDescriptor<Snapshot>(predicate: #Predicate {
            $0.contentHash == old && $0.udid == udid
        }))
        if others == 0 {
            try? FileManager.default.removeItem(at: file(udid, old))
            layouts[old] = nil
        }
    }

    /// Saves the index, or puts it back as it was.
    private func save() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// A device's snapshots, newest first.
    public func snapshots(_ udid: String) throws -> [Snapshot] {
        try context.fetch(FetchDescriptor(predicate: #Predicate { $0.udid == udid },
                                          sortBy: [SortDescriptor(\.date, order: .reverse)]))
    }

    public func latest(_ udid: String) throws -> Snapshot? {
        var descriptor = FetchDescriptor<Snapshot>(predicate: #Predicate { $0.udid == udid },
                                                   sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func latestFromPhone(_ udid: String, latest: Snapshot?) throws -> Snapshot? {
        if latest?.imported == false { return latest }
        var descriptor = FetchDescriptor<Snapshot>(predicate: #Predicate { $0.udid == udid && $0.imported == false },
                                                   sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// Devices with at least one snapshot.
    public func udids() throws -> Set<String> {
        Set(try context.fetch(FetchDescriptor<Snapshot>()).map(\.udid))
    }

    /// The layout file exactly as it was saved.
    public func data(of snapshot: Snapshot) throws -> Data {
        try Data(contentsOf: file(snapshot.udid, snapshot.contentHash))
    }

    public func layout(of snapshot: Snapshot) throws -> Layout {
        if let layout = layouts[snapshot.contentHash] { return layout }
        let layout = try Layout(iconState: data(of: snapshot))
        layouts[snapshot.contentHash] = layout
        return layout
    }

    /// The snapshot's gaps, one entry per page of its layout.
    public func pins(of snapshot: Snapshot) throws -> [[String: Int]] {
        Self.fitted(snapshot.pins, to: try layout(of: snapshot))
    }

    private func carried(from latest: Snapshot?, to layout: Layout) -> [[String: Int]] {
        guard let latest, let previous = try? self.layout(of: latest) else { return [] }
        let byPage = Dictionary(zip(previous.pageKeys, Self.fitted(latest.pins, to: previous)),
                                uniquingKeysWith: { first, _ in first })
        return layout.pageKeys.map { byPage[$0] ?? [:] }
    }

    private static func fitted(_ pins: [[String: Int]], to layout: Layout) -> [[String: Int]] {
        let count = layout.pages.count
        return Array(pins.prefix(count)) + Array(repeating: [:], count: max(0, count - pins.count))
    }

    private func file(_ udid: String, _ hash: String) -> URL {
        folder.appending(path: "Snapshots").appending(path: udid).appending(path: "\(hash).plist")
    }
}
