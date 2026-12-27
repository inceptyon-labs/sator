import DeviceService
import LayoutEngine
import SwiftUI

/// The changes Apply will make, then its progress and result.
struct ApplySheet: View {
    let model: AppModel
    let session: ApplySession
    /// Deleting apps can't be undone, so Apply asks once more when the list has any.
    @State private var confirmsDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetTitle(title: title, symbol: session.isRestore ? "clock.arrow.circlepath" : model.isPad(session.udid) ? "ipad.and.arrow.forward" : "iphone.and.arrow.forward")
            switch session.phase {
            case .preparing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the \(model.noun(session.udid))…")
                }
                Spacer(minLength: 0)
                buttons(cancel: "Cancel")
            case .ready(let plan):
                ready(plan)
            case .applying(let plan):
                PlanView(plan: plan, source: source).opacity(0.5)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(session.step ?? (plan.writesLayout ? "Saving a backup, writing, and reading it back…" : "Deleting apps…"))
                }
            case .done(let result, let pinned, let warning, let deletions):
                if let result {
                    ResultView(result: result, pinned: pinned, model: model, udid: session.udid)
                }
                DeletionsView(deletions: deletions)
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
                buttons(cancel: "Close")
            case .failed(let problem):
                Label {
                    Text(problem.message)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                .fixedSize(horizontal: false, vertical: true)
                if let details = problem.details {
                    DisclosureGroup("Details") {
                        Text(details)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Spacer(minLength: 0)
                buttons(cancel: "Close", apply: "Try Again") { model.workflow.prepare(session) }
            }
        }
        .padding(20)
        .frame(width: 560, alignment: .topLeading)
        .frame(minHeight: 220, maxHeight: 640, alignment: .topLeading)
        .interactiveDismissDisabled(isApplying)
    }

    @ViewBuilder private func ready(_ plan: ApplyPlan) -> some View {
        PlanView(plan: plan, source: source)
        if plan.isEmpty {
            buttons(cancel: "Close")
        } else if !model.canApply(session) {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("\(session.isRestore ? "Restoring" : "Applying") needs a license").font(.headline)
                LicenseEntry(license: model.license)
            }
            buttons(cancel: "Cancel")
        } else if plan.deleting.isEmpty {
            buttons(cancel: "Cancel", apply: session.isRestore ? "Restore" : "Apply")
        } else {
            buttons(cancel: "Cancel", apply: "Apply") { confirmsDeletion = true }
                .confirmationDialog(deletionQuestion(plan), isPresented: $confirmsDeletion) {
                    Button(plan.deleting.count == 1 ? "Delete App and Apply" : "Delete \(plan.deleting.count) Apps and Apply",
                           role: .destructive) { model.workflow.confirm(session) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("\(listed(plan.deleting.map(\.name))) will be deleted with \(plan.deleting.count == 1 ? "its" : "their") data. This can't be undone.")
                }
        }
    }

    private var source: IconSource {
        IconSource(assets: model.assets, udid: session.udid, fetches: model.isConnected(session.udid),
                   epoch: model.assets.epochs[session.udid] ?? 0)
    }

    private var title: String {
        let device = model.name(of: session.udid)
        switch session.source {
        case .draft: return "Apply to \(device)"
        case .restore(let snapshot):
            return "Restore \(snapshot.date.formatted(date: .abbreviated, time: .shortened)) to \(device)"
        }
    }

    private func deletionQuestion(_ plan: ApplyPlan) -> String {
        let apps = plan.deleting.count == 1 ? plan.deleting[0].name : "\(plan.deleting.count) apps"
        return "Delete \(apps) from \(model.name(of: session.udid))?"
    }

    private var isApplying: Bool {
        if case .applying = session.phase { true } else { false }
    }

    /// `action`: what the second button does; confirming the plan unless given.
    private func buttons(cancel: String, apply: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack {
            Spacer()
            Button(cancel) { model.applying = nil }
                .keyboardShortcut(.cancelAction)
            if let apply {
                Button(apply) { if let action { action() } else { model.workflow.confirm(session) } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct PlanView: View {
    let plan: ApplyPlan
    let source: IconSource

    private var noun: String { plan.metrics.isPad ? "iPad" : "phone" }

    var body: some View {
        if plan.isEmpty {
            ContentUnavailableView("Nothing to change", systemImage: "checkmark.circle",
                                   description: Text("The \(noun) already shows this layout."))
        } else {
            // As tall as the list, up to the sheet's limit, then it scrolls.
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
        }
    }

    private var content: some View {
        let items = plan.current.layout.itemsByIdentity.merging(plan.target.itemsByIdentity) { $1 }
        return VStack(alignment: .leading, spacing: 16) {
            if plan.phoneChanged {
                Label("The Home Screen changed on the \(noun) after you started editing. This list is against the \(noun) as it is now, so it also undoes those changes.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if !plan.leftOut.isEmpty {
                Label("Left out, since they aren't on the \(noun) anymore: \(plan.leftOut.joined(separator: ", ")).",
                      systemImage: "info.circle")
            }
            if !plan.deleting.isEmpty {
                section("Delete from the \(noun)") {
                    ForEach(plan.deleting, id: \.bundleID) { app in
                        ChangeLine(line: .init(symbol: "trash.circle.fill", color: .red, text: app.name,
                                               identity: "app:\(app.bundleID)"), items: items, source: source)
                    }
                    Text("Their data on the \(noun) is deleted too. This can't be undone.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(changeGroups(plan.diff, planned: true, deleting: Set(plan.deleting.map(\.bundleID)))) { group in
                section(group.title) {
                    ForEach(group.lines.indices, id: \.self) { index in
                        ChangeLine(line: group.lines[index], items: items, source: source)
                    }
                }
            }
            if !plan.pinChanges.isEmpty {
                section("Gaps") {
                    ForEach(plan.pinChanges, id: \.self) { line in
                        Label(line, systemImage: "pin")
                    }
                }
            }
            if plan.writesLayout {
                section("Before you apply") {
                    Group {
                        Text("The current layout is saved first. If the \(noun) doesn't read back as sent, it's written back.")
                        if plan.metrics.isPad {
                            Text("Gaps you left between items on the iPad close, since Sator can't read or write them there yet.")
                        }
                        Text("If a Focus shows chosen Home Screen pages, choose them again on the \(noun) afterwards.")
                        if plan.movesWidgets {
                            Text("Widgets that moved or changed size can lose their settings and may need setting up again.")
                        }
                        if plan.resizesWidgets {
                            Text("Not every widget comes in every size. If one looks wrong afterwards, change its size back or restore the layout from before.")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(_ title: String, @ViewBuilder lines: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            lines()
        }
    }
}

private struct ResultView: View {
    let result: ApplyResult
    let pinned: Bool
    let model: AppModel
    let udid: String

    private var noun: String { model.noun(udid) }

    var body: some View {
        switch result.outcome {
        case .verified:
            Label("Done. The \(noun) reads back as sent.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            if pinned {
                Text("Gaps can't be read back, so check that the items set apart are in their spots on the \(noun).")
                    .foregroundStyle(.secondary)
            }
            Text("Written in \(result.writeTime.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))).")
                .foregroundStyle(.secondary)
        case .rolledBack(let got):
            Label("The \(noun) didn't take the layout as sent, so the layout from before was written back. Nothing changed.",
                  systemImage: "arrow.uturn.backward.circle.fill")
                .foregroundStyle(.orange)
            mismatch(got)
        case .rollbackFailed(let got):
            Label("The \(noun) didn't take the layout as sent, and putting back the layout from before couldn't be confirmed. The layout from before Apply is saved in history: restore it from the list.",
                  systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
            mismatch(got)
        }
    }

    private func mismatch(_ got: LayoutEngine.Layout) -> some View {
        Text("What the \(noun) showed after the write: \(got.summary.words).")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

/// Which apps Apply deleted, and why any weren't: one line per reason, so a failure that
/// stopped them all doesn't fill the sheet.
private struct DeletionsView: View {
    let deletions: [Deletion]

    var body: some View {
        let deleted = deletions.filter { $0.failure == nil }
        if !deleted.isEmpty {
            Label("Deleted \(listed(deleted.map(\.name))).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .fixedSize(horizontal: false, vertical: true)
        }
        let failures = deletions.failures
        ForEach(failures, id: \.reason) { failure in
            Label("\(listed(failure.names)) \(failure.names.count == 1 ? "wasn't" : "weren't") deleted: \(failure.reason)",
                  systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !failures.isEmpty {
            Text("Apps that weren't deleted are still in To Delete.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

extension ApplyPlan {
    /// A widget moves when it changes place or size, or its page moves.
    var movesWidgets: Bool {
        let before = Self.widgetPlaces(current.layout)
        if Self.widgetPlaces(target).contains(where: { id, place in before[id].map { $0 != place } ?? false }) {
            return true
        }
        return !diff.movedPages.isEmpty || diff.changes.contains {
            guard $0.identity.hasPrefix("widget") else { return false }
            switch $0.kind {
            case .moved, .resized: return true
            default: return false
            }
        }
    }

    var resizesWidgets: Bool {
        diff.changes.contains { if case .resized = $0.kind { true } else { false } }
    }

    /// Each widget's page and place on it, by identity. A move within a page is a reorder to the
    /// diff, but it still moves the widget.
    private static func widgetPlaces(_ layout: LayoutEngine.Layout) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for (p, page) in layout.pages.enumerated() {
            for (i, item) in page.enumerated() where item.identity.hasPrefix("widget") { out[item.identity] = [p, i] }
        }
        return out
    }
}
