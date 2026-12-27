import DeviceService
import SwiftUI

struct MenuContent: View {
    let model: AppModel
    let updater: Updater
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.connectedDevices.isEmpty {
                Text("No iPhone or iPad found. Connect one with a cable to pair it for Wi-Fi.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            ForEach(shownDevices) { device in
                DeviceCard(device: device, model: model)
            }
            // The window may be closed with a draft open.
            if let draft = model.draft, draft.hasChanges {
                Label("Editing \(model.name(of: draft.udid)). The changes haven't been applied.",
                      systemImage: "square.and.pencil")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            // The nightly export runs with no window open.
            if let problem = model.background.exportProblem {
                ProblemNote(message: problem).padding(.horizontal, 4)
            }
            if let version = updater.newVersion {
                HStack {
                    Label("Sator \(version) is available.", systemImage: "arrow.down.circle")
                        .font(.callout)
                    Spacer()
                    Button("Update…") { updater.checkForUpdates() }
                        .controlSize(.small)
                }
                .padding(.horizontal, 4)
            }
            HStack {
                Button("Open Sator") {
                    NotificationCenter.default.post(name: .showMainWindow, object: nil)
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                Menu {
                    Button("Settings…") {
                        openSettings()
                        NSApplication.shared.activate()
                    }
                    if updater.isAvailable {
                        Button("Check for Updates…") { updater.checkForUpdates() }
                    }
                    Divider()
                    Button("Quit Sator") { NSApplication.shared.terminate(nil) }
                } label: {
                    Label("More", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
                .help("Settings, updates and Quit")
            }
            .padding(.top, 2)
        }
        .padding(12)
        .frame(width: 340)
        // The menu's own glass takes on whatever is behind it, and text on it gets hard to read.
        .background(Color(nsColor: .windowBackgroundColor))
        // Each time the menu opens, its window becomes key; onAppear may run only the first time.
        .background(KeyWindowObserver {
            model.background.hasUnseenNotes = false
            updater.hasUnseenVersion = false
        })
    }

    /// The connected ones, and ones that went away with a note or new apps still waiting.
    private var shownDevices: [DeviceEntry] {
        model.deviceEntries.filter {
            $0.info != nil || model.background.notes[$0.udid] != nil || model.inbox.apps[$0.udid] != nil
        }
    }
}

/// Calls back each time the window it's in becomes key.
private struct KeyWindowObserver: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Watcher {
        let view = Watcher()
        view.action = action
        return view
    }

    func updateNSView(_ view: Watcher, context: Context) {
        view.action = action
    }

    final class Watcher: NSView {
        var action: (() -> Void)?
        private var token: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            token.map(NotificationCenter.default.removeObserver)
            token = nil
            guard let window else { return }
            token = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                           queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.action?() }
            }
            if window.isKeyWindow { action?() }
        }
    }
}

/// A device, what its last read and checks found, and its new apps.
private struct DeviceCard: View {
    let device: DeviceEntry
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DeviceHeading(model: model, device: device)
            Group {
                ForEach(model.problems(device), id: \.self) { ProblemNote(message: $0) }
                if case .done(let summary, _, let date, _) = model.reads[device.udid] {
                    Text("Read at \(date.formatted(date: .omitted, time: .shortened)) · \(summary.shortWords)")
                        .foregroundStyle(.secondary)
                        .help(summary.words)
                }
                // The new apps have their own heading below.
                if let note = model.background.notes[device.udid], note.text != newAppsTitle {
                    Text("\(note.text) (found \(note.when))")
                }
                if let apps = model.inbox.apps[device.udid] { newApps(apps) }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, DeviceHeading.indent)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10, style: .continuous))
        // Which kind of device it is comes with its grid.
        .task { await model.assets.load(device.udid) }
    }

    private var newAppsTitle: String? {
        model.inbox.apps[device.udid].map { $0.count == 1 ? "1 new app" : "\($0.count) new apps" }
    }

    /// Apps installed since the last read, and a way to file them. They wait here whether or not
    /// their device is still connected.
    @ViewBuilder private func newApps(_ apps: [NewAppInbox.NewApp]) -> some View {
        Divider()
        VStack(alignment: .leading, spacing: 2) {
            Text(newAppsTitle ?? "").font(.callout.weight(.medium))
            Text(listed(apps.map(\.name))).foregroundStyle(.secondary)
        }
        HStack {
            Button("File New Apps") { Task { await model.background.fileNewApps(device.udid) } }
                .help("Opens a draft with the new apps where Settings ▸ New Apps sends them, for you to review and apply")
            Button("Clear") { model.inbox.remove(device.udid, apps.map(\.bundleID)) }
        }
        .controlSize(.small)
        if let problem = model.background.filingProblems[device.udid] {
            ProblemNote(message: problem)
        }
    }
}
