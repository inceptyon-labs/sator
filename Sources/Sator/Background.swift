import AppKit
import Foundation
import LayoutEngine
import Observation
import OSLog
import Store

private let log = Logger(subsystem: "com.inceptyon.sator", category: "background")

/// What the last checks found on a device, for the menu bar.
struct DeviceNote: Equatable {
    let date: Date
    let text: String

    var when: String {
        Calendar.current.isDateInToday(date) ? "at \(date.formatted(date: .omitted, time: .shortened))"
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}

enum BackgroundSettings {
    /// Minutes between checks of each connected device; 0 turns them off.
    static let intervalKey = "checkMinutes"
    static let defaultInterval = 30
    static let intervals = [0, 15, 30, 60, 120]
    /// The folder the latest layouts are copied to each night; empty for none.
    static let exportFolderKey = "exportFolder"
    /// When the last export ran, as seconds since 2001.
    static let lastExportKey = "lastExport"
    /// Exports run once a day, from this hour on.
    static let exportHour = 3
}

// MARK: - checks

/// Checks the devices every so often, exports their layouts each night, and files the new apps
/// the checks find.
@MainActor
@Observable
final class BackgroundChecks {
    /// What the last checks found per device, for the menu bar, and whether it's been seen.
    private(set) var notes: [String: DeviceNote] = [:]
    var hasUnseenNotes = false
    /// Why filing a device's new apps didn't open a draft.
    private(set) var filingProblems: [String: String] = [:]
    var exportProblem: String?
    @ObservationIgnored private var lastExportAttempt: Date?
    private(set) var isExporting = false
    @ObservationIgnored private var quietUntil: Date?
    /// When each device was last read.
    @ObservationIgnored var lastChecked: [String: Date] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private unowned let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    /// Checks each connected device every so often, and catches up after the Mac sleeps.
    func start() {
        UserDefaults.standard.register(defaults: [BackgroundSettings.intervalKey: BackgroundSettings.defaultInterval])
        // Often, so a phone whose Wi-Fi comes and goes while it sleeps is caught while it's there.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            // Wi-Fi and the devices take a moment to come back.
            MainActor.assumeIsolated { self?.quietUntil = Date().addingTimeInterval(30) }
        }
    }

    private func tick() {
        if let quietUntil, Date() < quietUntil { return }
        let minutes = UserDefaults.standard.integer(forKey: BackgroundSettings.intervalKey)
        if minutes > 0 {
            for device in model.devices.devices where isDue(device.udid, minutes: minutes) {
                model.read(device.udid)
            }
        }
        // A device read at the same time would be exported from its snapshot before this one.
        if !model.devices.devices.contains(where: { model.isReading($0.udid) }) { exportIfDue() }
    }

    /// A device is read again once the interval has passed since it was last read, unless a
    /// read or a write is under way.
    private func isDue(_ udid: String, minutes: Int) -> Bool {
        guard !model.isReading(udid), !(model.isApplying && model.applying?.udid == udid) else { return false }
        guard let last = lastChecked[udid] else { return true }
        return Date().timeIntervalSince(last) >= Double(minutes * 60) - 5
    }

    /// After a read: compares the installed apps with the ones known before, files new ones
    /// in the inbox, and leaves a note when something changed since the last read. `changes`
    /// are the layout's.
    func checkApps(_ udid: String, changes: LayoutDiff?) async {
        var pieces: [String] = []
        do {
            let apps = try await model.devices.installedApps(udid)
            model.installed[udid] = apps
            let (added, removed) = model.inbox.update(udid, installed: apps)
            pieces += appChanges(added: added.count, removed: removed.count)
        } catch {
            log.error("listing the apps of \(udid, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            // The layout was read, so the next check comes a minute from now, not a whole interval.
            let minutes = UserDefaults.standard.integer(forKey: BackgroundSettings.intervalKey)
            if minutes > 0 { lastChecked[udid] = Date().addingTimeInterval(60 - Double(minutes * 60)) }
        }
        pieces += changes?.changedPlaces ?? []
        leaveNote(udid, pieces)
    }

    func appChanges(added: Int, removed: Int) -> [String] {
        (added == 0 ? [] : [added == 1 ? "1 new app" : "\(added) new apps"])
            + (removed == 0 ? [] : [removed == 1 ? "1 app deleted" : "\(removed) apps deleted"])
    }

    func leaveNote(_ udid: String, _ pieces: [String]) {
        guard !pieces.isEmpty else { return }
        let text = pieces.joined(separator: ", ")
        notes[udid] = DeviceNote(date: Date(), text: text.prefix(1).uppercased() + text.dropFirst())
        hasUnseenNotes = true
        log.notice("\(udid, privacy: .public): \(text, privacy: .public)")
    }
}

// MARK: - nightly export

extension BackgroundChecks {
    /// Once a day, from 3 in the morning or the first check after, copies each device's
    /// latest layout to the chosen folder. A failed export tries again an hour later.
    private func exportIfDue() {
        guard let folder = exportFolder else { return }
        let now = Date()
        let calendar = Calendar.current
        guard calendar.component(.hour, from: now) >= BackgroundSettings.exportHour else { return }
        let last = UserDefaults.standard.double(forKey: BackgroundSettings.lastExportKey)
        if last > 0, calendar.isDate(Date(timeIntervalSinceReferenceDate: last), inSameDayAs: now) { return }
        if let attempt = lastExportAttempt, now.timeIntervalSince(attempt) < 3600 { return }
        exportLatest(to: folder)
    }

    var exportFolder: URL? {
        guard let path = UserDefaults.standard.string(forKey: BackgroundSettings.exportFolderKey), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Writes each device's latest snapshot to the folder, named by device and the snapshot's
    /// date. A snapshot exported before is skipped. The files are written off the main actor,
    /// since a server that stopped answering can hold them up for minutes.
    func exportLatest(to folder: URL) {
        guard !isExporting else { return }
        lastExportAttempt = Date()
        var files: [(name: String, data: Data)] = []
        var problems: [String] = []
        for (udid, snapshots) in model.layouts.history {
            guard let snapshot = snapshots.first(where: { !$0.imported }) else { continue }
            let device = model.name(of: udid).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let stamp = snapshot.date.formatted(Date.VerbatimFormatStyle(
                format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                timeZone: .current, calendar: .current))
            do {
                files.append(("\(device) \(stamp).plist", try model.layouts.layoutFileData(snapshot, deviceName: model.name(of: udid))))
            } catch {
                problems.append("\(model.name(of: udid)): \(error)")
            }
        }
        isExporting = true
        let toWrite = files
        Task {
            let (written, failures) = await Task.detached { writeExports(toWrite, to: folder) }.value
            problems += failures
            isExporting = false
            // The folder was changed or turned off meanwhile.
            guard exportFolder?.path == folder.path else { return }
            if problems.isEmpty {
                UserDefaults.standard.set(Date().timeIntervalSinceReferenceDate, forKey: BackgroundSettings.lastExportKey)
                exportProblem = nil
                log.notice("exported \(written) layouts")
            } else {
                exportProblem = "The last export failed. " + problems.joined(separator: " ")
                log.error("export failed: \(problems.count) problems")
            }
        }
    }
}

private func writeExports(_ files: [(name: String, data: Data)], to folder: URL) -> (Int, [String]) {
    guard FileManager.default.fileExists(atPath: folder.path) else {
        return (0, ["\(folder.path) isn't there. If it's on a server, connect to it."])
    }
    var written = 0
    var problems: [String] = []
    for file in files {
        let url = folder.appending(path: file.name)
        // A snapshot that took an app update's data since is written again.
        if FileManager.default.fileExists(atPath: url.path), (try? Data(contentsOf: url)) == file.data { continue }
        do {
            try file.data.write(to: url, options: .atomic)
            written += 1
        } catch {
            problems.append("\(file.name): \(error.localizedDescription)")
        }
    }
    return (written, problems)
}

// MARK: - new apps

/// Apps installed since Sator last read each device, until they're filed or cleared. The
/// apps known per device are kept too, so a new one is told apart after a restart.
@MainActor
@Observable
final class NewAppInbox {
    struct NewApp: Codable, Hashable, Identifiable {
        let bundleID: String
        let name: String
        var id: String { bundleID }
    }

    private struct Saved: Codable {
        var known: [String: Set<String>]
        var apps: [String: [NewApp]]
        /// Missing in files from before it was kept.
        var arrived: [String: [String: Date]]?
    }

    private(set) var apps: [String: [NewApp]] = [:]
    @ObservationIgnored private var known: [String: Set<String>] = [:]
    /// When each app first showed up, by device, for four weeks. Clearing the list keeps it.
    @ObservationIgnored private var arrived: [String: [String: Date]] = [:]
    @ObservationIgnored private let file: URL

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Sator/inbox.plist")) {
        self.file = file
        reload()
    }

    /// Another copy of Sator, such as a development build, may have changed the file.
    private func reload() {
        guard let data = try? Data(contentsOf: file),
              let saved = try? PropertyListDecoder().decode(Saved.self, from: data) else { return }
        known = saved.known
        arrived = saved.arrived ?? [:]
        if saved.apps != apps { apps = saved.apps }
    }

    /// Takes in a device's installed apps. The first time, they're only remembered. Returns
    /// the apps new since the last time, and the ones gone.
    @discardableResult
    func update(_ udid: String, installed: [InstalledApp]) -> (added: [NewApp], removed: [String]) {
        reload()
        let shown = installed.filter(\.isShownInLibrary)
        let current = Set(shown.map(\.bundleID))
        guard let before = known[udid] else {
            known[udid] = current
            save()
            return ([], [])
        }
        let added = shown.filter { !before.contains($0.bundleID) }
            .map { NewApp(bundleID: $0.bundleID, name: $0.name ?? $0.bundleID) }
        // One that Sator has stopped showing is still installed.
        let removed = before.subtracting(installed.map(\.bundleID)).sorted()
        guard !added.isEmpty || !removed.isEmpty else { return ([], []) }
        known[udid] = current
        apps[udid, default: []].removeAll { !current.contains($0.bundleID) }
        apps[udid, default: []] += added
        for app in added { arrived[udid, default: [:]][app.bundleID] = .now }
        arrived[udid] = arrived[udid]?.filter { current.contains($0.key) && $0.value.timeIntervalSinceNow > -28 * 86400 }
        if apps[udid]?.isEmpty == true { apps[udid] = nil }
        save()
        return (added, removed)
    }

    /// Which of these apps were installed in the last four weeks, as far as Sator has seen, or
    /// aren't known yet. Ones there when it first read the device don't count.
    func recentlyInstalled(_ udid: String, among bundleIDs: some Sequence<String>) -> Set<String> {
        let known = known[udid] ?? [], arrived = arrived[udid] ?? [:]
        let waiting = Set((apps[udid] ?? []).map(\.bundleID))
        return Set(bundleIDs.filter {
            !known.contains($0) || waiting.contains($0) || arrived[$0].map { $0.timeIntervalSinceNow > -28 * 86400 } == true
        })
    }

    func remove(_ udid: String, _ bundleIDs: [String]) {
        reload()
        apps[udid]?.removeAll { bundleIDs.contains($0.bundleID) }
        if apps[udid]?.isEmpty == true { apps[udid] = nil }
        save()
    }

    private func save() {
        do {
            try PropertyListEncoder().encode(Saved(known: known, apps: apps, arrived: arrived)).write(to: file, options: .atomic)
        } catch {
            log.error("saving the new apps failed: \(String(describing: error), privacy: .public)")
        }
    }
}

extension FilingRule {
    static let rulesKey = "filingRules"
    /// Where apps no rule matches go: true for the App Library, false to stay where iOS put them.
    static let othersToLibraryKey = "filingOthersToLibrary"

    static func load() -> [FilingRule] {
        guard let data = UserDefaults.standard.data(forKey: rulesKey) else { return [] }
        return (try? JSONDecoder().decode([FilingRule].self, from: data)) ?? []
    }

    static func save(_ rules: [FilingRule]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: rulesKey)
    }
}

extension BackgroundChecks {
    /// Opens a draft with the device's new apps where the rules send them, for the user to
    /// review and apply. They leave the inbox.
    func fileNewApps(_ udid: String) async {
        guard let requested = model.inbox.apps[udid].map({ Set($0.map(\.bundleID)) }), !requested.isEmpty else { return }
        filingProblems[udid] = nil
        guard canFile(udid), let draft = await filingDraft(udid) else { return }
        let revision = draft.revision
        let found = await model.categories.categories(for: Array(requested))
        if model.installed[udid] == nil { model.installed[udid] = try? await model.devices.installedApps(udid) }
        guard model.stillCurrent(draft, revision) else { return }
        // Apps deleted from the phone meanwhile have left the inbox.
        let entries = (model.inbox.apps[udid] ?? []).filter { requested.contains($0.bundleID) }
        guard !entries.isEmpty, Self.hasRules else { return }
        let filing = file(entries, categories: found, in: draft)
        // Apps that couldn't be filed stay, to try again.
        model.inbox.remove(udid, filing.handled)
        draft.message = filing.summary
        model.opensWindow = true
    }

    private static var hasRules: Bool {
        !FilingRule.load().isEmpty || UserDefaults.standard.bool(forKey: FilingRule.othersToLibraryKey)
    }

    /// Whether filing can start; `filingProblems` says why when it can't.
    private func canFile(_ udid: String) -> Bool {
        guard model.applying == nil else {
            filingProblems[udid] = "Close the list of changes first."
            model.opensWindow = true
            return false
        }
        guard Self.hasRules else {
            filingProblems[udid] = "There are no rules yet. Add them in Settings ▸ New Apps."
            return false
        }
        return true
    }

    /// The device's open draft, or a new one. Nil, with `filingProblems` saying why, when
    /// there's none to file in.
    private func filingDraft(_ udid: String) async -> Draft? {
        let opened = model.draft
        await model.assets.load(udid)
        // A draft starts from the phone as it is now, so Apply doesn't undo changes made there since.
        if model.draft == nil, model.isConnected(udid) {
            while model.isReading(udid) { try? await Task.sleep(for: .milliseconds(250)) }
            guard await model.readNow(udid) else {
                filingProblems[udid] = "\(model.name(of: udid)) couldn't be read. Try again."
                return nil
            }
        }
        guard model.draft === opened, model.applying == nil else {
            filingProblems[udid] = "The editor changed meanwhile. Try again."
            return nil
        }
        if model.draft == nil {
            // An imported layout would bring back whatever was on the phone then.
            guard let snapshot = model.layouts.history[udid]?.first(where: { !$0.imported }), model.canEdit(snapshot) else {
                filingProblems[udid] = "Read \(model.name(of: udid)) first."
                return nil
            }
            model.startEditing(snapshot)
        }
        guard let draft = model.draft, draft.udid == udid else {
            filingProblems[udid] = "A draft of \(model.name(of: model.draft?.udid ?? "")) is open. Apply or discard it first."
            model.opensWindow = true
            return nil
        }
        return draft
    }

    /// Moves the apps where the rules send them, as one edit.
    private func file(_ apps: [NewAppInbox.NewApp], categories: [String: String], in draft: Draft) -> Filing {
        let rules = FilingRule.load()
        let othersToLibrary = UserDefaults.standard.bool(forKey: FilingRule.othersToLibraryKey)
        let byCategory = rules.contains { if case .category = $0.match { true } else { false } }
        let offloaded = Set((model.installed[draft.udid] ?? []).filter(\.isOffloaded).map(\.bundleID))
        var filing = Filing()
        draft.edit { layout in
            for app in apps {
                let forApp = rules.contains { if case .app(let id, _) = $0.match { id == app.bundleID } else { false } }
                // Without its category, a category rule might have sent it somewhere else.
                if !forApp, byCategory, !model.categories.isKnown(app.bundleID) {
                    filing.unknown.append(app.name)
                    continue
                }
                guard let destination = FilingRule.destination(for: app.bundleID, category: categories[app.bundleID],
                                                               rules: rules, othersToLibrary: othersToLibrary) else {
                    filing.handled.append(app.bundleID)
                    continue
                }
                do {
                    if try layout.file(app.bundleID, offloaded: offloaded.contains(app.bundleID), to: destination) {
                        filing.filed.append(app.name)
                    }
                    filing.handled.append(app.bundleID)
                } catch {
                    filing.problems.append("\(app.name): \(error)")
                }
            }
        }
        return filing
    }
}

/// How filing new apps went.
private struct Filing {
    /// Names of the apps a rule moved.
    var filed: [String] = []
    /// Bundle ids of the apps that are done with, moved or not.
    var handled: [String] = []
    var problems: [String] = []
    /// Names of the apps whose category couldn't be looked up.
    var unknown: [String] = []

    var summary: String {
        var problems = problems
        if !unknown.isEmpty {
            problems.append("The App Store didn't answer for \(listed(unknown)), so \(unknown.count == 1 ? "it stays" : "they stay") in New Apps.")
        }
        var summary = filed.isEmpty ? "No rule moved the new apps." : "Filed \(listed(filed)). Review the changes, then apply them."
        if !problems.isEmpty { summary += " " + problems.joined(separator: " ") }
        return summary
    }
}
