import AppKit
import DeviceService
import Foundation
import LayoutEngine
import Observation
import OSLog
import Store
import SwiftData
import UniformTypeIdentifiers

private let log = Logger(subsystem: "com.inceptyon.sator", category: "devices")

/// A device in the window: connected now, or known from its history.
struct DeviceEntry: Identifiable {
    let udid: String
    let name: String
    /// Nil when it isn't connected.
    let info: DeviceInfo?

    var id: String { udid }
}

@MainActor
@Observable
final class AppModel {
    enum ReadState {
        case reading
        case done(Summary, Transport, Date, total: Duration)
        case failed(String)
    }

    let devices: DeviceService
    let assets: DeviceAssets
    let layouts: LayoutHistory
    /// Apps installed since the last read, per device.
    let inbox: NewAppInbox
    let license: License
    @ObservationIgnored let categories = CategoryStore()
    @ObservationIgnored private(set) lazy var workflow = ApplyWorkflow(devices: devices, model: self)
    @ObservationIgnored private(set) lazy var background = BackgroundChecks(model: self)
    private(set) var reads: [String: ReadState] = [:]
    private(set) var pairing: Set<String> = []
    private(set) var pairingErrors: [String: String] = [:]
    var selection: PersistentIdentifier?
    /// Someone picked a snapshot in the sidebar. Until then, the first device read gets shown.
    @ObservationIgnored private var chosen = false
    var fileError: String?
    /// Why the changes kept at the last quit couldn't be opened. Their file stays until this is answered.
    var keptDraftProblem: String?
    /// The Home Screen being edited; the window shows the editor while there is one.
    var draft: Draft?
    /// The change list and Apply in progress.
    var applying: ApplySession?
    /// Discard was asked for on a draft with changes.
    var confirmingDiscard = false
    /// Quit was asked for while a draft has changes.
    var confirmingQuit = false
    /// The panel on the right: what changed when browsing, the App Library while editing.
    var showsInspector = true
    /// The history on the left. Editing hides it, since it can't be used then.
    var showsSidebar = true
    /// The window should open, as for a draft kept from the last quit. The menu bar icon opens it.
    var opensWindow = false
    var showsHelp = false
    /// A sort by most used couldn't read the app use.
    var needsFullDiskAccess = false
    /// Making folders with Apple Intelligence, while its sheet is up.
    var smartFolders: SmartFolders?
    /// Arranging from a request typed in words, while its sheet is up.
    var smartArrange: SmartArrange?
    /// Installed apps per device, for the App Library tray and Apply.
    var installed: [String: [InstalledApp]] = [:]
    var installedErrors: [String: String] = [:]
    /// Phones whose installed apps didn't answer once and are being asked again.
    var installedRetrying: Set<String> = []

    @ObservationIgnored private var retrying: Set<String> = []
    /// Devices that dropped out moments ago, as they last were. Wi-Fi routes come and go, and
    /// the window shouldn't flicker or read again with each one.
    private(set) var lingering: [String: DeviceInfo] = [:]
    /// When each device last dropped out.
    @ObservationIgnored private var leftAt: [String: Date] = [:]
    @ObservationIgnored private var present: [String: DeviceInfo] = [:]
    /// AI clients' connection.
    @ObservationIgnored private var mcp: MCPServer?

    /// Nothing runs, and no device is looked for, until `start`.
    init(devices: DeviceService, assets: DeviceAssets, layouts: LayoutHistory, inbox: NewAppInbox,
         license: License = License(isRequired: false)) {
        self.devices = devices
        self.assets = assets
        self.layouts = layouts
        self.inbox = inbox
        self.license = license
        layouts.onAdd = { [weak self] snapshot, before in
            // The window follows the device's latest snapshot while it's showing that, or nothing.
            guard let self, selection == nil || selection == before?.persistentModelID else { return }
            selection = snapshot.persistentModelID
        }
    }

    convenience init() {
        let devices = DeviceService()
        let folder = URL.applicationSupportDirectory.appending(path: "Sator")
        let assets = DeviceAssets(devices: devices, grids: folder.appending(path: "Grids"))
        self.init(devices: devices, assets: assets, layouts: LayoutHistory(folder: folder, assets: assets),
                  inbox: NewAppInbox(), license: License())
        start()
    }

    private func start() {
        selection = deviceEntries.lazy.compactMap { self.layouts.history[$0.udid]?.first?.persistentModelID }.first
        restoreSavedDraft()
        devices.onDevicesChanged = { [weak self] devices in
            self?.devicesChanged(devices)
        }
        devices.start()
        mcp = MCPServer(model: self)
        mcp?.start()
        background.start()
        Task { await license.run() }
    }

    /// Another copy of Sator running at the same time answers AI clients, and this one waits.
    var otherCopyAnswersAIClients: Bool { mcp?.otherCopyAnswers ?? false }

    func willTerminate() {
        mcp?.stop()
    }

    /// Connected devices, counting ones that dropped out moments ago.
    var connectedDevices: [DeviceInfo] {
        devices.devices + lingering.values.filter { device in !devices.devices.contains { $0.udid == device.udid } }
    }

    var deviceEntries: [DeviceEntry] {
        Set(layouts.history.keys).union(connectedDevices.map(\.udid)).map { udid in
            let info = connectedDevices.first { $0.udid == udid }
            return DeviceEntry(udid: udid, name: info?.name ?? devices.savedName(udid) ?? "Device", info: info)
        }.sorted { $0.name < $1.name }
    }

    var selectedSnapshot: Snapshot? {
        guard let selection else { return nil }
        return layouts.history.values.lazy.flatMap { $0 }.first { $0.persistentModelID == selection }
    }

    func name(of udid: String) -> String {
        deviceEntries.first { $0.udid == udid }?.name ?? "Device"
    }

    func isReading(_ udid: String) -> Bool {
        if case .reading = reads[udid] { true } else { false }
    }

    func isConnected(_ udid: String) -> Bool {
        connectedDevices.contains { $0.udid == udid }
    }

    // MARK: - reading

    /// Reads each device when it shows up, unless it was only gone for a moment.
    private func devicesChanged(_ list: [DeviceInfo]) {
        let now = Date()
        let current = Dictionary(list.map { ($0.udid, $0) }, uniquingKeysWith: { first, _ in first })
        for (udid, info) in present where current[udid] == nil {
            leftAt[udid] = now
            lingering[udid] = info
            Task {
                try? await Task.sleep(for: Self.grace)
                if leftAt[udid] == now { lingering[udid] = nil }
            }
        }
        let before = present
        present = current
        log.notice("devices: \(list.map { "\($0.udid) [\($0.transports.map(\.description).joined(separator: ", "))]" }.joined(separator: "; "), privacy: .public)")
        for device in list {
            lingering[device.udid] = nil
            let away = leftAt.removeValue(forKey: device.udid).map { now.timeIntervalSince($0) }
            // A draft's App Library is read again when its phone comes back, however short the time away.
            if draft?.udid == device.udid, away != nil || reads[device.udid] == nil { loadInstalled(device.udid) }
            // Another device coming or going is no reason to try this one again.
            let failed = if case .failed = reads[device.udid] { before[device.udid] != device } else { false }
            guard reads[device.udid] == nil || failed || away.map({ $0 >= Self.rereadAfter }) == true else { continue }
            read(device.udid)
        }
    }

    /// How long a device that dropped out still shows as connected.
    private static let grace = Duration.seconds(10)
    /// How long a device has to be gone to be read again when it comes back.
    private static let rereadAfter: TimeInterval = 60

    func read(_ udid: String) {
        if case .reading = reads[udid] { return }
        reads[udid] = .reading
        Task { await performRead(udid) }
    }

    /// Reads the Home Screen and waits for it. False when it failed or couldn't be saved, or a
    /// read was under way.
    @discardableResult
    func readNow(_ udid: String) async -> Bool {
        if case .reading = reads[udid] { return false }
        reads[udid] = .reading
        return await performRead(udid)
    }

    private func performRead(_ udid: String) async -> Bool {
        background.lastChecked[udid] = Date()
        let before = layouts.latestRead(udid)
        do {
            let result = try await devices.readLayout(udid)
            let total = (result.connectTime ?? .zero) + result.readTime
            // At launch the selection is whichever device sorts first; show the one that's here.
            if !chosen, selectedSnapshot.map({ !isConnected($0.udid) }) ?? true {
                selection = layouts.history[udid]?.first?.persistentModelID
            }
            log.notice("read \(udid, privacy: .public) via \(result.transport.description, privacy: .public): connect \(result.connectTime?.description ?? "reused", privacy: .public), read \(result.readTime.description, privacy: .public) | \(result.layout.summary.description, privacy: .public)")
            let saved = layouts.save(result.data, udid: udid, source: result.transport.description)
            reads[udid] = saved == nil
                ? .failed("The Home Screen was read, but it isn't in the history. \(layouts.historyError ?? "")")
                : .done(result.layout.summary, result.transport, Date(), total: total)
            await assets.refresh(udid)
            Task { await assets.saveIcons(of: result.layout, udid) }
            // From the last read, since a layout file imported meanwhile was never on the device.
            let changes = before.flatMap { before in saved.flatMap { before === $0 ? nil : layouts.diff(from: before, to: $0) } }
            await background.checkApps(udid, changes: changes)
            return saved != nil
        } catch {
            reads[udid] = .failed(Problem(error, while: .reading, on: noun(udid)).message)
            log.error("read \(udid, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            retryLater(udid)
            return false
        }
    }

    /// A failed read tries again every minute while the device is still there, so a phone
    /// that was locked since it restarted is read once it's unlocked.
    private func retryLater(_ udid: String) {
        guard retrying.insert(udid).inserted else { return }
        Task {
            try? await Task.sleep(for: .seconds(60))
            retrying.remove(udid)
            guard isConnected(udid), case .failed = reads[udid] else { return }
            read(udid)
        }
    }

    func pairForWiFi(_ udid: String) {
        guard pairing.insert(udid).inserted else { return }
        pairingErrors[udid] = nil
        Task {
            defer { pairing.remove(udid) }
            do {
                try await devices.pairForWiFi(udid)
                log.notice("paired \(udid, privacy: .public) for Wi-Fi")
            } catch {
                pairingErrors[udid] = Problem(error, while: .pairing, on: "device").message
                log.error("pairing \(udid, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: - kept drafts and layout files

    /// A draft kept over the last quit opens again, on the snapshot it was edited from.
    /// Opens the changes kept at the last quit. Their file goes once they're open; when they
    /// can't be, the window says why and the file stays until that's answered.
    private func restoreSavedDraft() {
        guard layouts.isAvailable, let data = try? Data(contentsOf: SavedDraft.url) else { return }
        guard let saved = try? SavedDraft(data: data) else {
            log.error("the saved draft couldn't be read")
            keptDraftProblem = "The file they were kept in can't be read."
            opensWindow = true
            return
        }
        guard let snapshot = layouts.history[saved.udid]?.first(where: { abs($0.date.timeIntervalSince(saved.baseDate)) < 0.001 }),
              let layout = layouts.layout(of: snapshot) else {
            log.error("the saved draft's snapshot couldn't be opened")
            keptDraftProblem = "They were made to \(name(of: saved.udid))'s Home Screen as of \(saved.baseDate.formatted(date: .abbreviated, time: .shortened)), and that snapshot can't be opened."
            opensWindow = true
            return
        }
        Task {
            // The grid comes from the cache, which loads in the background.
            await assets.load(snapshot.udid)
            guard draft == nil else { return }
            guard let metrics = assets.metrics[snapshot.udid] else {
                log.error("the saved draft's grid isn't known")
                keptDraftProblem = "Sator doesn't know the size of \(name(of: saved.udid))'s Home Screen grid anymore. Connect it, then open Sator again."
                opensWindow = true
                return
            }
            draft = Draft(udid: snapshot.udid, base: layout, baseDate: snapshot.date, pins: layouts.pins(of: snapshot),
                          metrics: metrics, saved: saved)
            try? FileManager.default.removeItem(at: SavedDraft.url)
            select(snapshot.persistentModelID)
            opensWindow = true
        }
    }

    /// Deletes the changes kept at the last quit that couldn't be opened.
    func discardKeptDraft() {
        try? FileManager.default.removeItem(at: SavedDraft.url)
        keptDraftProblem = nil
    }

    func select(_ id: PersistentIdentifier?) {
        selection = id
        chosen = true
    }

    func export(_ snapshot: Snapshot) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.propertyList]
        let name = name(of: snapshot.udid)
        panel.nameFieldStringValue = "\(name) \(snapshot.date.formatted(.iso8601.year().month().day())).plist"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try layouts.layoutFileData(snapshot, deviceName: name).write(to: url, options: .atomic)
        } catch {
            fileError = "Couldn't export the layout: \(error)"
        }
    }

    /// Adds a layout file to its device's history. A bare icon-state plist names no device,
    /// so it goes to the device whose history is selected.
    func importLayout() {
        guard layouts.isAvailable else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.propertyList]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try LayoutFile(data: Data(contentsOf: url))
            guard let udid = file.udid ?? selectedSnapshot?.udid else {
                fileError = "This file doesn't say which device it's from. Select that device's history, then import it again."
                return
            }
            selection = try layouts.add(file, to: udid).persistentModelID
        } catch {
            fileError = "Couldn't import the layout: \(error)"
        }
    }
}
