import AppKit
import Foundation
import LayoutEngine
import OSLog
import SQLite3

private let log = Logger(subsystem: "com.inceptyon.sator", category: "usage")

/// How often the apps on an iPhone or iPad are opened, from the app-use history iCloud syncs to this
/// Mac for Siri. macOS lets an app read it only with Full Disk Access. It's read when arranging
/// needs it and never kept or logged.
enum AppUsage {
    enum Failure: Error {
        case needsFullDiskAccess
        case notSynced
        case otherPhone
        case incomplete
        /// For deleting only.
        case pad

        var message: String {
            switch self {
            case .needsFullDiskAccess:
                "Sator needs Full Disk Access to see which apps you use most."
            case .notSynced:
                "This device's app use isn't on this Mac. It syncs through iCloud when both use the same Apple Account and have Siri on in their iCloud settings."
            case .otherPhone:
                "Sator can't be sure which app history on this Mac is this device's, so it can't tell which apps you don't use. After an iOS update or deleting an app, that can take a few days."
            case .incomplete:
                "This device's app history on this Mac has gaps or isn't up to date, so Sator can't tell which apps you don't use."
            case .pad:
                "Sator picks apps to delete by use only on an iPhone so far. On an iPad, use Delete App in an app's menu."
            }
        }
    }

    /// About as long as the history goes back.
    private static let days = 28.0
    private static let folder = URL.libraryDirectory.appending(path: "Biome")

    /// How many times each app was opened in the last four weeks on the device with these apps:
    /// the one that used the most of them. Good enough to sort by, not to delete by.
    static func opens(on apps: Set<String>, isPad: Bool) async throws(Failure) -> [String: Int] {
        try await bestMatch(for: apps, isPad: isPad).opens
    }

    @concurrent static func bestMatch(for apps: Set<String>, isPad: Bool) async throws(Failure) -> AppUseHistory {
        let histories = try devices(isPad: isPad).map(\.history)
        func matches(_ history: AppUseHistory) -> Int { history.opens.keys.count { apps.contains($0) } }
        guard let best = histories.max(by: { matches($0) < matches($1) }), matches(best) > 0 else { throw .notSynced }
        log.notice("app use read")
        return best
    }

    /// The history of one iPhone, only if it matches that phone and has no holes, so
    /// that an app missing from it wasn't opened. The history doesn't name its devices, but it
    /// has their iOS build: it's the phone's when no other iPhone here has that build and the
    /// apps opened lately are on the phone.
    @concurrent static func history(build: String, installed: Set<String>,
                                    in folder: URL = folder) async throws(Failure) -> AppUseHistory {
        // Another with this build counts even if its history can't be read: it could be the one.
        let phones = try devices(isPad: false, in: folder)
        let found = phones.filter { $0.build == build }
        guard found.count == 1, let history = found.first?.history, history.matches(installed: installed) else { throw .otherPhone }
        // The build syncs a while after an update, so it could be another iPhone's with the same apps.
        guard phones.count(where: { $0.history.matches(installed: installed) }) == 1 else { throw .otherPhone }
        guard history.isComplete else { throw .incomplete }
        return history
    }

    /// The iPhones or iPads whose history syncs here, with their iOS build and the last four weeks of use.
    private static func devices(isPad: Bool, in folder: URL = folder) throws(Failure) -> [(build: String, history: AppUseHistory)] {
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "sync").path)
        } catch CocoaError.fileReadNoPermission {
            throw .needsFullDiskAccess
        } catch {
            throw .notSynced
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // Platform 2 is an iPhone, 1 an iPad. The model column holds the iOS build. macOS writes
        // to the database too, and locks it for a moment when it does.
        guard sqlite3_open_v2(folder.appending(path: "sync/sync.db").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_busy_timeout(db, 3000) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT device_identifier, model FROM DevicePeer WHERE platform = \(isPad ? 1 : 2)", -1, &statement, nil) == SQLITE_OK
        else {
            log.error("reading the synced devices failed: \(String(cString: sqlite3_errmsg(db)), privacy: .public)")
            throw .notSynced
        }
        var devices: [(id: String, build: String)] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let id = sqlite3_column_text(statement, 0) {
                devices.append((String(cString: id), sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""))
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else {
            log.error("reading the synced devices failed: \(String(cString: sqlite3_errmsg(db)), privacy: .public)")
            throw .notSynced
        }
        let now = Date.now
        return devices.map { ($0.build, AppUseHistory(files: files(of: $0.id, in: folder), span: now.addingTimeInterval(-days * 86400)...now)) }
    }

    /// The files of a device's history, nil for one that couldn't be read. Its subfolder holds deletions.
    private static func files(of device: String, in folder: URL) -> [Data?] {
        let stream = folder.appending(path: "streams/restricted/App.InFocus/remote/\(device)")
        guard let files = try? FileManager.default.contentsOfDirectory(at: stream, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return files
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true && !$0.lastPathComponent.hasPrefix(".") }
            .map { try? Data(contentsOf: $0) }
    }

    @MainActor static func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}
