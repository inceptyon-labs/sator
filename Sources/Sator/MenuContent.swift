import DeviceService
import SwiftUI

struct MenuContent: View {
    let model: AppModel
    let updater: Updater
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.connectedDevices.isEmpty {
                Text("No iPhone or iPad found. Connect one with a cable to pair it for Wi-Fi.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.connectedDevices) { device in
                DeviceRow(device: device, model: model)
            }
            // A device that went away after a check still has its note.
            ForEach(model.deviceEntries.filter { !model.isConnected($0.udid) && model.background.notes[$0.udid] != nil }) { device in
                if let note = model.background.notes[device.udid] {
                    Text("\(device.name): \(note.text) (found \(note.when))")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // New apps wait here whether or not their device is still connected.
            ForEach(model.deviceEntries.filter { model.inbox.apps[$0.udid] != nil }) { device in
                NewAppsRow(udid: device.udid, name: device.name, model: model)
            }
            // The window may be closed with a draft open.
            if let draft = model.draft, draft.hasChanges {
                Label("Editing \(model.name(of: draft.udid)). The changes haven't been applied.",
                      systemImage: "square.and.pencil")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The nightly export runs with no window open.
            if let problem = model.background.exportProblem {
                Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Open Sator") {
                    NotificationCenter.default.post(name: .showMainWindow, object: nil)
                }
                Button("Settings…") {
                    openSettings()
                    NSApplication.shared.activate()
                }
                if updater.isAvailable {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                }
                Spacer()
                Button("Quit Sator") { NSApplication.shared.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(14)
        // Wide enough for the buttons a release build has.
        .frame(width: 400)
        // The menu's own glass takes on whatever is behind it, and text on it gets hard to read.
        .background(Color(nsColor: .windowBackgroundColor))
        // Each time the menu opens, its window becomes key; onAppear may run only the first time.
        .background(KeyWindowObserver { model.background.hasUnseenNotes = false })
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

/// Apps installed since the last read, and a way to file them.
private struct NewAppsRow: View {
    let udid: String
    let name: String
    let model: AppModel

    var body: some View {
        let apps = model.inbox.apps[udid] ?? []
        VStack(alignment: .leading, spacing: 4) {
            Text("New on \(name)").font(.headline)
            Text(listed(apps.map(\.name)))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("File New Apps") { Task { await model.background.fileNewApps(udid) } }
                    .help("Opens a draft with the new apps where Settings ▸ New Apps sends them, for you to review and apply")
                Button("Clear") { model.inbox.remove(udid, apps.map(\.bundleID)) }
            }
            .controlSize(.small)
            if let problem = model.background.filingProblems[udid] {
                Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DeviceRow: View {
    let device: DeviceInfo
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(device.name ?? "Device", systemImage: model.isPad(device.udid) ? "ipad" : "iphone").font(.headline)
                Spacer()
                StatusDot(isOn: true)
                Text(connectionStatus(device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            status
            if let note = model.background.notes[device.udid] {
                Text("\(note.text) (found \(note.when))")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Read Home Screen") { model.read(device.udid) }
                    .disabled(isReading)
                if device.usbDevice != nil && !device.isPairedForWiFi {
                    Button(model.pairing.contains(device.udid) ? "Pairing…" : "Pair for Wi-Fi") {
                        model.pairForWiFi(device.udid)
                    }
                    .disabled(model.pairing.contains(device.udid))
                }
            }
            .controlSize(.small)
            if let error = model.pairingErrors[device.udid] {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isReading: Bool {
        if case .reading = model.reads[device.udid] { true } else { false }
    }

    @ViewBuilder private var status: some View {
        switch model.reads[device.udid] {
        case .reading:
            Text("Reading…").font(.caption).foregroundStyle(.secondary)
        case .done(let summary, _, let date, _):
            Text("Read at \(date.formatted(date: .omitted, time: .shortened)): \(summary.words)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        case nil:
            EmptyView()
        }
    }
}
