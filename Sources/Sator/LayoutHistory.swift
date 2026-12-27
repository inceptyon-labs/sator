import Foundation
import LayoutEngine
import Observation
import OSLog
import Store
import SwiftData

private let log = Logger(subsystem: "com.inceptyon.sator", category: "devices")

/// The saved snapshots of each device, and what changed from one to the next.
@MainActor
@Observable
final class LayoutHistory {
    /// The source of a layout file that names no device.
    static let unboundSource = "Imported, device unknown"
    /// The sources of layouts Sator wrote.
    static let appliedSource = "Applied", restoredSource = "Restored"

    /// Snapshots per device, newest first.
    private(set) var history: [String: [Snapshot]] = [:]
    /// Why the history can't be opened, or why the last layout wasn't saved.
    var historyError: String? { saveError ?? loadError }
    private var loadError: String?
    private var saveError: String?
    /// Called with a snapshot just added, and the device's latest before it.
    @ObservationIgnored var onAdd: ((Snapshot, _ before: Snapshot?) -> Void)?

    @ObservationIgnored private let assets: DeviceAssets
    @ObservationIgnored private let store: SnapshotStore?
    @ObservationIgnored private var diffs: [String: LayoutDiff] = [:]
    @ObservationIgnored private var gapLines: [String: [String]] = [:]
    @ObservationIgnored private var fingerprints: [String: Fingerprint] = [:]

    /// `folder` holds the snapshots and their index.
    init(folder: URL, assets: DeviceAssets) {
        self.assets = assets
        do {
            store = try SnapshotStore(folder: folder)
        } catch {
            store = nil
            loadError = "History is unavailable: \(error)"
            log.error("opening history failed: \(String(describing: error), privacy: .public)")
        }
        load()
    }

    private func load() {
        guard let store else { return }
        do {
            for udid in try store.udids() {
                history[udid] = try store.snapshots(udid)
                Task { await assets.load(udid) }
            }
        } catch {
            loadError = "History is unavailable: \(error)"
            log.error("loading history failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// False when the store couldn't be opened, so nothing can be saved or shown.
    var isAvailable: Bool { store != nil }

    func layout(of snapshot: Snapshot) -> Layout? {
        try? store?.layout(of: snapshot)
    }

    /// The gaps on the phone with this snapshot's layout, per page.
    func pins(of snapshot: Snapshot) -> [[String: Int]] {
        (try? store?.pins(of: snapshot)) ?? []
    }

    /// The device's latest snapshot that isn't from a file: the layout it had when last read.
    func latestRead(_ udid: String) -> Snapshot? {
        history[udid]?.first { !$0.imported }
    }

    func isLatestRead(_ snapshot: Snapshot) -> Bool {
        latestRead(snapshot.udid)?.persistentModelID == snapshot.persistentModelID
    }

    /// A layout file that names no device can't be written: it may be another phone's.
    func canWrite(_ snapshot: Snapshot) -> Bool {
        snapshot.source != Self.unboundSource
    }

    /// The snapshot before this one, from the same device.
    func previous(of snapshot: Snapshot) -> Snapshot? {
        guard let list = history[snapshot.udid],
              let index = list.firstIndex(where: { $0.persistentModelID == snapshot.persistentModelID }),
              index + 1 < list.count else { return nil }
        return list[index + 1]
    }

    /// Whether this is the layout the device had before Sator last wrote one.
    func isBeforeLastWrite(_ snapshot: Snapshot) -> Bool {
        guard let list = history[snapshot.udid],
              let written = list.firstIndex(where: { [Self.appliedSource, Self.restoredSource].contains($0.source) })
        else { return false }
        let before = list[(written + 1)...].first { !$0.imported }
        return before?.persistentModelID == snapshot.persistentModelID
    }

    /// What changed since the previous snapshot; nil for a device's first.
    func diff(for snapshot: Snapshot) -> LayoutDiff? {
        previous(of: snapshot).flatMap { diff(from: $0, to: snapshot) }
    }

    func diff(from previous: Snapshot, to snapshot: Snapshot) -> LayoutDiff? {
        let key = "\(previous.contentHash)>\(snapshot.contentHash)"
        if let diff = diffs[key] { return diff }
        guard let old = layout(of: previous), let new = layout(of: snapshot) else { return nil }
        let diff = LayoutDiff(from: old, to: new)
        diffs[key] = diff
        return diff
    }

    /// The small picture of a snapshot in the history.
    func fingerprint(of snapshot: Snapshot) -> Fingerprint? {
        let previous = previous(of: snapshot)
        let metrics = assets.metrics[snapshot.udid] ?? .phone
        let key = "\(previous?.contentHash ?? "")>\(snapshot.contentHash)|\(metrics.columns)x\(metrics.rows)"
        if let fingerprint = fingerprints[key] { return fingerprint }
        guard let layout = layout(of: snapshot) else { return nil }
        let fingerprint = Fingerprint(layout, previous: previous.flatMap(self.layout(of:)), diff: diff(for: snapshot),
                                      metrics: metrics)
        fingerprints[key] = fingerprint
        return fingerprint
    }

    /// Gaps placed, moved or closed since the previous snapshot. Reads don't show gaps, so
    /// these come from what Sator wrote.
    func gapChanges(for snapshot: Snapshot) -> [String] {
        guard let previous = previous(of: snapshot) else { return [] }
        let key = "\(previous.persistentModelID)>\(snapshot.persistentModelID)"
        if let lines = gapLines[key] { return lines }
        let (oldPins, newPins) = (pins(of: previous), pins(of: snapshot))
        var lines: [String] = []
        if (oldPins + newPins).contains(where: { !$0.isEmpty }), let diff = diff(for: snapshot),
           let old = layout(of: previous), let new = layout(of: snapshot) {
            let columns = assets.metrics[snapshot.udid]?.columns ?? HomeScreenMetrics.phone.columns
            lines = diff.pinChanges(from: (old, oldPins), to: (new, newPins), columns: columns)
        }
        gapLines[key] = lines
        return lines
    }

    /// Adds a snapshot unless the layout is unchanged. `pins`: the gaps a write placed. Leave
    /// them out for a read. Nil, with `historyError` saying why, when it couldn't be saved.
    @discardableResult
    func save(_ data: Data, udid: String, source: String, pins: [[String: Int]]? = nil, imported: Bool = false) -> Snapshot? {
        guard let store else { return nil }
        do {
            let before = history[udid]?.first
            guard let snapshot = try store.add(data, udid: udid, source: source, pins: pins, imported: imported) else {
                // Another copy of Sator may have saved a snapshot since.
                history[udid] = try store.snapshots(udid)
                saveError = nil
                return history[udid]?.first
            }
            history[udid] = try store.snapshots(udid)
            saveError = nil
            onAdd?(snapshot, before)
            Task { await assets.load(udid) }
            log.notice("saved snapshot \(snapshot.contentHash.prefix(12), privacy: .public) of \(udid, privacy: .public)")
            return snapshot
        } catch {
            saveError = "Saving the layout failed: \(error)"
            log.error("saving snapshot of \(udid, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Adds a layout file to a device's history. Returns its snapshot, or the device's latest
    /// when the file adds nothing.
    func add(_ file: LayoutFile, to udid: String) throws -> Snapshot {
        guard let snapshot = try save(file.layout.iconState.binaryData(), udid: udid,
                                      source: file.udid == nil ? Self.unboundSource : "Imported", imported: true) else {
            throw ExportError(historyError ?? "History is unavailable.")
        }
        return snapshot
    }

    /// A snapshot as a layout file. One imported without a device stays without one.
    func layoutFileData(_ snapshot: Snapshot, deviceName: String) throws -> Data {
        guard let store else { throw ExportError("History is unavailable.") }
        return try LayoutFile(layout: store.layout(of: snapshot), udid: canWrite(snapshot) ? snapshot.udid : nil,
                              deviceName: deviceName, date: snapshot.date).data()
    }
}

struct ExportError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
