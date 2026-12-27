import DeviceService
import Foundation
import LayoutEngine
import Observation
import OSLog
import Store

private let log = Logger(subsystem: "com.inceptyon.sator", category: "editing")

/// The list of changes for one Apply or Restore, and its progress.
@MainActor
@Observable
final class ApplySession: Identifiable {
    enum Source {
        case draft(Draft)
        case restore(Snapshot)
    }

    enum Phase {
        case preparing
        case ready(ApplyPlan)
        case applying(ApplyPlan)
        /// The result is nil when only apps were deleted, so no layout was written.
        case done(ApplyResult?, pinned: Bool, warning: String?, deletions: [Deletion])
        case failed(Problem)
    }

    let id = UUID()
    let udid: String
    let source: Source
    var phase: Phase = .preparing
    /// What Apply is doing now, when it's past the write.
    var step: String?

    init(udid: String, source: Source) {
        self.udid = udid
        self.source = source
    }

    var isRestore: Bool {
        if case .restore = source { true } else { false }
    }
}

/// What Apply will write, against the phone as it was just read.
struct ApplyPlan {
    let current: LayoutRead
    let currentPins: [[String: Int]]
    let target: Layout
    let targetPins: [[String: Int]]
    let diff: LayoutDiff
    /// Items placed apart from the others, or put back in line.
    let pinChanges: [String]
    /// Items left out because they aren't on the phone anymore.
    let leftOut: [String]
    /// The phone changed after editing started, so the list includes undoing those changes.
    let phoneChanged: Bool
    /// The grid the pins were placed on.
    let metrics: HomeScreenMetrics
    /// The draft's revision the list was made from.
    let revision: Int?
    /// Apps deleted from the phone after the layout is written.
    let deleting: [Deletion]

    var writesLayout: Bool { !diff.isEmpty || !pinChanges.isEmpty }
    var isEmpty: Bool { !writesLayout && deleting.isEmpty }
}

/// An app Apply deletes from the phone, and how that went.
struct Deletion: Hashable {
    let bundleID: String
    let name: String
    /// Why it wasn't deleted; nil once it was, and before Apply.
    var failure: String?
}

extension [Deletion] {
    /// The apps that weren't deleted, grouped by why, in order.
    var failures: [(reason: String, names: [String])] {
        var groups: [(reason: String, names: [String])] = []
        for app in self {
            guard let reason = app.failure else { continue }
            if let index = groups.firstIndex(where: { $0.reason == reason }) {
                groups[index].names.append(app.name)
            } else {
                groups.append((reason, [app.name]))
            }
        }
        return groups
    }
}

/// What Apply asks of a device. `DeviceService` answers it, or a stand-in in tests.
@MainActor
protocol ApplyDevices {
    func readLayout(_ udid: String) async throws -> LayoutRead
    func installedApps(_ udid: String) async throws -> [InstalledApp]
    func apply(_ udid: String, _ request: ApplyRequest) async throws -> ApplyResult
    func uninstall(_ udid: String, bundleID: String) async throws
}

extension DeviceService: ApplyDevices {}

/// Makes the list of changes for a draft or a snapshot, and once the user confirms it, writes
/// the layout and deletes the apps in To Delete.
@MainActor
final class ApplyWorkflow {
    private let devices: any ApplyDevices
    private unowned let model: AppModel

    init(devices: any ApplyDevices, model: AppModel) {
        self.devices = devices
        self.model = model
    }

    /// Reads the phone and its apps, and makes the list of changes against what it shows now.
    func prepare(_ session: ApplySession) {
        session.phase = .preparing
        let udid = session.udid
        Task {
            do {
                guard model.isConnected(udid) else {
                    throw DeviceServiceError("\(model.name(of: udid)) isn't connected. Connect it with a cable or bring it onto the same Wi-Fi.")
                }
                session.phase = .ready(try await plan(for: session))
            } catch {
                session.phase = .failed(Problem(error, while: .preparing, on: model.noun(udid)))
                // The error can name the device, which logs shouldn't.
                let reason = String(describing: error).replacingOccurrences(of: model.name(of: udid), with: udid)
                log.error("preparing apply for \(udid, privacy: .public) failed: \(reason, privacy: .public)")
            }
        }
    }

    func plan(for session: ApplySession) async throws -> ApplyPlan {
        let udid = session.udid
        let read = try await devices.readLayout(udid)
        // The read is the backup: without it saved, nothing is written. It also says which
        // gaps the phone has, since a read can't show them.
        guard let backup = model.layouts.save(read.data, udid: udid, source: read.transport.description) else {
            throw DeviceServiceError("The current layout couldn't be saved as a backup, so nothing will be written. \(model.layouts.historyError ?? "")")
        }
        let apps = try await devices.installedApps(udid)
        model.installed[udid] = apps
        if !model.knowsGrid(udid) { await model.assets.refresh(udid) }
        guard let metrics = model.assets.metrics[udid] else {
            throw DeviceServiceError("\(model.name(of: udid)) didn't say how big its Home Screen's grid is, so nothing was changed. Try again.")
        }

        var editable: EditableLayout
        var phoneChanged = false
        var revision: Int?
        switch session.source {
        case .draft(let draft):
            editable = draft.layout
            revision = draft.revision
            phoneChanged = draft.base.signature != read.layout.signature
        case .restore(let snapshot):
            guard model.layouts.canWrite(snapshot), let layout = model.layouts.layout(of: snapshot) else {
                throw DeviceServiceError("This snapshot can't be written to the \(model.noun(udid)).")
            }
            editable = EditableLayout(layout, pins: model.layouts.pins(of: snapshot), metrics: metrics)
        }
        let leftOut = editable.prune(installed: apps, current: read.layout)
        let deleting = try deletions(editable, installed: apps)
        // Deleting an app takes every copy of it off the Home Screen, so the layout written
        // first leaves them out too.
        let doomed = Set(deleting.map(\.bundleID))
        editable.remove((editable.dock + editable.pages.flatMap(\.entries) + editable.parked)
            .flatMap { [$0] + $0.contents }
            .filter { $0.appID.map(doomed.contains) ?? false }
            .map(\.id))
        let (target, targetPins) = editable.output
        // Pins are cells on a grid, and a write (or its undo) sends them on the draft's, so
        // that has to be the phone's.
        let currentPins = model.layouts.pins(of: backup)
        if (targetPins + currentPins).contains(where: { !$0.isEmpty }),
           editable.metrics.columns != metrics.columns || editable.metrics.rows != metrics.rows {
            throw DeviceServiceError("The \(model.noun(udid))'s grid isn't the one the gaps were placed on. Edit the layout again.")
        }
        let installedNames = Dictionary(apps.compactMap { app in app.name.map { (app.bundleID, $0) } }) { a, _ in a }
        let diff = LayoutDiff(from: read.layout, to: target, appNames: installedNames)
        return ApplyPlan(
            current: read, currentPins: currentPins, target: target, targetPins: targetPins, diff: diff,
            pinChanges: diff.pinChanges(from: (read.layout, currentPins), to: (target, targetPins),
                                        columns: editable.metrics.columns, appNames: installedNames),
            leftOut: leftOut, phoneChanged: phoneChanged, metrics: editable.metrics, revision: revision,
            deleting: deleting)
    }

    /// Writes the plan with backup and readback.
    func confirm(_ session: ApplySession) {
        guard case .ready(let plan) = session.phase, model.canApply(session) else { return }
        if case .draft(let draft) = session.source, draft.revision != plan.revision {
            session.phase = .failed(Problem("The layout changed after the list was made. Review the changes again."))
            return
        }
        session.phase = .applying(plan)
        session.step = nil
        let udid = session.udid
        Task {
            do {
                var result: ApplyResult?
                var warning: String?
                if plan.writesLayout {
                    (result, warning) = try await write(plan, session: session)
                }
                let written = result.map { if case .verified = $0.outcome { true } else { false } } ?? true
                let deletions = await delete(plan, written: written, session: session)
                keepUndeleted(deletions, plan: plan, session: session)
                session.phase = .done(result, pinned: plan.targetPins.contains { !$0.isEmpty }, warning: warning,
                                      deletions: deletions)
                if result != nil { await model.assets.refresh(udid) }
            } catch {
                session.phase = .failed(Problem(error, while: .applying, on: model.noun(udid)))
                log.error("apply to \(udid, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Deletes the plan's apps, only when the layout is on the phone as sent or needed no write.
    private func delete(_ plan: ApplyPlan, written: Bool, session: ApplySession) async -> [Deletion] {
        var deletions = plan.deleting
        guard written else {
            for index in deletions.indices {
                deletions[index].failure = "The layout didn't go through, so it wasn't deleted."
            }
            return deletions
        }
        let udid = session.udid
        var stopped: String?
        for index in deletions.indices {
            if let stopped {
                // A phone that stopped answering would make each of the rest wait out its retries.
                deletions[index].failure = "Not tried, since deleting \(stopped) failed."
                continue
            }
            session.step = "Deleting \(deletions[index].name)…"
            do {
                try await devices.uninstall(udid, bundleID: deletions[index].bundleID)
                log.notice("deleted an app from \(udid, privacy: .public)")
            } catch {
                deletions[index].failure = "\(error)"
                stopped = deletions[index].name
                let reason = String(describing: error).replacingOccurrences(of: deletions[index].bundleID, with: "the app")
                log.error("deleting an app from \(udid, privacy: .public) failed: \(reason, privacy: .public)")
            }
        }
        if !deletions.isEmpty { await settle(&deletions, udid: udid, layout: plan.target) }
        return deletions
    }

    /// Checks the deletions against the apps the phone lists now: one that failed but is gone
    /// was deleted after all. The phone takes a deleted app's widgets off its pages, so then
    /// the Home Screen is read again.
    private func settle(_ deletions: inout [Deletion], udid: String, layout: Layout) async {
        if let apps = try? await devices.installedApps(udid) {
            model.installed[udid] = apps
            // Apps deleted here aren't news for the menu bar, but ones added since the last check are.
            let added = model.inbox.update(udid, installed: apps).added
            model.background.leaveNote(udid, model.background.appChanges(added: added.count, removed: 0))
            let present = Set(apps.map(\.bundleID))
            for index in deletions.indices where !present.contains(deletions[index].bundleID) {
                deletions[index].failure = nil
            }
        } else {
            let gone = Set(deletions.filter { $0.failure == nil }.map(\.bundleID))
            model.installed[udid]?.removeAll { gone.contains($0.bundleID) }
        }
        let gone = Set(deletions.filter { $0.failure == nil }.map(\.bundleID))
        let widgets = (layout.dock + layout.pages.flatMap { $0 }).contains { $0.value.mentions(gone) }
        if widgets { model.read(udid) }
    }

    /// Apps that weren't deleted stay in To Delete, to apply again. A draft the write closed
    /// opens again on the new layout with them; one that's still open loses the deleted ones.
    private func keepUndeleted(_ deletions: [Deletion], plan: ApplyPlan, session: ApplySession) {
        let undeleted = deletions.filter { $0.failure != nil }.map(\.bundleID)
        let deleted = Set(deletions.filter { $0.failure == nil }.map(\.bundleID))
        if case .draft(let applied) = session.source, applied === model.draft {
            if !plan.writesLayout, undeleted.isEmpty {
                // Only apps were deleted, so the phone's layout stays as it is.
                model.draft = nil
            } else if !deleted.isEmpty {
                let ids = applied.layout.toDelete.filter { $0.appID.map(deleted.contains) ?? false }.map(\.id)
                applied.edit { $0.remove(ids) }
            }
        } else if !undeleted.isEmpty, model.draft == nil, let snapshot = model.layouts.history[session.udid]?.first {
            model.startEditing(snapshot)
            if let draft = model.draft { model.deleteLibraryApps(undeleted, draft: draft) }
        }
    }

    /// Writes the plan's layout, saves what the phone reads back, and closes the draft once
    /// it's on the phone. Returns the result and a warning about saving.
    private func write(_ plan: ApplyPlan, session: ApplySession) async throws -> (ApplyResult, String?) {
        let udid = session.udid
        let request = ApplyRequest(target: plan.target, pins: plan.targetPins, expected: plan.current.layout,
                                   expectedPins: plan.currentPins, metrics: plan.metrics)
        let result = try await devices.apply(udid, request)
        let source: String
        let pins: [[String: Int]]?
        switch result.outcome {
        case .verified:
            source = session.isRestore ? LayoutHistory.restoredSource : LayoutHistory.appliedSource
            pins = plan.targetPins
        case .rolledBack:
            source = "Read after Apply"
            pins = plan.currentPins
        case .rollbackFailed:
            source = "Read after Apply"
            pins = nil
        }
        log.notice("apply to \(udid, privacy: .public): \(String(describing: result.outcome).prefix(20), privacy: .public), write \(result.writeTime.description, privacy: .public)")
        var warning: String?
        if let snapshot = model.layouts.save(result.after.data, udid: udid, source: source, pins: pins) {
            model.selection = snapshot.persistentModelID
            if case .verified = result.outcome, case .draft(let applied) = session.source, applied === model.draft {
                model.draft = nil
            }
        } else if case .verified = result.outcome {
            // Reads don't show gaps, so keep the draft: it's the only record of them.
            warning = "The new layout couldn't be saved, so the draft stays open. \(model.layouts.historyError ?? "")"
        } else {
            warning = "The layout last read from the \(model.noun(udid)) couldn't be saved in history. \(model.layouts.historyError ?? "")"
        }
        return (result, warning)
    }

    /// The apps in To Delete that are still on the phone, once each. One the phone doesn't list
    /// as installed by the user stops the list.
    private func deletions(_ layout: EditableLayout, installed: [InstalledApp]) throws -> [Deletion] {
        let apps = Dictionary(installed.map { ($0.bundleID, $0) }) { first, _ in first }
        var seen = Set<String>()
        return try layout.toDelete.compactMap { entry in
            guard let id = entry.appID, let app = apps[id], seen.insert(id).inserted else { return nil }
            if let refusal = AppModel.deletionRefusal(app) { throw DeviceServiceError("\(refusal) Take it out of To Delete.") }
            return Deletion(bundleID: id, name: app.name ?? id)
        }
    }
}
