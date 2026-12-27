import AppKit
import LayoutEngine
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let updater: Updater

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings(model: model, updater: updater) }
            Tab("New Apps", systemImage: "tray.and.arrow.down") { NewAppSettings(model: model) }
            Tab("AI Clients", systemImage: "sparkles") { AIClientSettings(model: model) }
            if model.license.isRequired {
                Tab("License", systemImage: "key") { LicenseSettings(license: model.license) }
            }
        }
    }
}

extension View {
    /// A settings tab, as tall as what's in it. One that could outgrow the screen scrolls instead.
    @ViewBuilder func settingsTab(scrolls: Bool = false) -> some View {
        if scrolls {
            formStyle(.grouped).frame(width: 560, height: 620)
        } else {
            formStyle(.grouped)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 560)
        }
    }
}

/// What a section's settings do, in small type below it.
struct SettingsFooter: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The version of Sator, and updates to it.
private struct UpdateSettings: View {
    @Bindable var updater: Updater

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sator \(Self.version)").font(.title3.weight(.semibold))
                    status.font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if updater.newVersion != nil {
                    Button("Update…") { updater.checkForUpdates() }.buttonStyle(.borderedProminent)
                } else if updater.isAvailable {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                }
            }
            if updater.isAvailable {
                Toggle("Check for updates automatically", isOn: $updater.checksAutomatically)
            }
        }
    }

    private var status: Text {
        if let version = updater.newVersion { return Text("Sator \(version) is available.") }
        guard updater.isAvailable else { return Text("This build doesn't update itself.") }
        guard let date = updater.lastCheck else { return Text("Not checked for updates yet.") }
        let time = date.formatted(date: .omitted, time: .shortened)
        return Text("Last checked \(Calendar.current.isDateInToday(date) ? "today" : date.formatted(date: .abbreviated, time: .omitted)) at \(time).")
    }
}

private struct GeneralSettings: View {
    let model: AppModel
    let updater: Updater
    @AppStorage(BackgroundSettings.intervalKey) private var interval = BackgroundSettings.defaultInterval
    @AppStorage(BackgroundSettings.exportFolderKey) private var exportFolder = ""
    @AppStorage(BackgroundSettings.lastExportKey) private var lastExport: Double = 0

    var body: some View {
        Form {
            UpdateSettings(updater: updater)
            Section {
                Picker("Read connected devices", selection: $interval) {
                    ForEach(BackgroundSettings.intervals, id: \.self) { minutes in
                        Text(Self.words(minutes)).tag(minutes)
                    }
                }
            } footer: {
                SettingsFooter("Devices are also read when they connect. If the layout changed, Sator keeps a snapshot and marks its menu bar icon. Reading never changes anything on the device.")
            }
            Section {
                Toggle("Export layouts every night", isOn: exports)
                if !exportFolder.isEmpty {
                    LabeledContent("Folder") {
                        Text((exportFolder as NSString).abbreviatingWithTildeInPath)
                            .truncationMode(.middle)
                            .lineLimit(1)
                            .help(exportFolder)
                        Button("Change…") { choose() }
                    }
                    LabeledContent {
                        Button(model.background.isExporting ? "Exporting…" : "Export Now") {
                            model.background.exportLatest(to: URL(fileURLWithPath: exportFolder, isDirectory: true))
                        }
                        .disabled(model.background.isExporting)
                    } label: {
                        Text("Last export")
                        if let problem = model.background.exportProblem {
                            Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(lastExport > 0
                                 ? Date(timeIntervalSinceReferenceDate: lastExport).formatted(date: .abbreviated, time: .shortened) : "None yet")
                        }
                    }
                }
            } footer: {
                SettingsFooter("The latest layout of each device is copied to a folder you choose, such as one on a server, after 3 a.m. Sator can import the files.")
            }
        }
        .settingsTab()
    }

    /// Turning it on asks for the folder, and it stays off without one.
    private var exports: Binding<Bool> {
        Binding { !exportFolder.isEmpty } set: { isOn in
            if isOn {
                choose()
            } else {
                exportFolder = ""
                model.background.exportProblem = nil
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportFolder = url.path
        model.background.exportProblem = nil
    }

    static func words(_ minutes: Int) -> String {
        switch minutes {
        case 0: "Never"
        case 60: "Every hour"
        case let m where m % 60 == 0: "Every \(m / 60) hours"
        default: "Every \(minutes) minutes"
        }
    }
}

/// Chooses an installed app for a rule. Apart from the form, so typing a folder's name there
/// doesn't sort the apps again.
private struct AppPicker: View {
    let model: AppModel
    @Binding var app: String

    var body: some View {
        let apps = apps
        if apps.isEmpty {
            Text("Connect a device to choose one of its apps.").foregroundStyle(.secondary)
        } else {
            Picker("App", selection: $app) {
                Text("Choose…").tag("")
                ForEach(apps, id: \.bundleID) { app in Text(app.name ?? app.bundleID).tag(app.bundleID) }
            }
        }
    }

    /// Apps installed on the devices read since Sator started, by name.
    private var apps: [InstalledApp] {
        var seen = Set<String>()
        return model.installed.values.flatMap { $0 }
            .filter { $0.isShownInLibrary && $0.type == .user && seen.insert($0.bundleID).inserted }
            .sorted { ($0.name ?? $0.bundleID).localizedStandardCompare($1.name ?? $1.bundleID) == .orderedAscending }
    }
}

private struct NewAppSettings: View {
    let model: AppModel
    @State private var rules = FilingRule.load()
    @AppStorage(FilingRule.othersToLibraryKey) private var othersToLibrary = false
    @State private var matchesApp = false
    @State private var category = FilingRule.categories.first!
    @State private var app = ""
    @State private var destinationKind = 0
    @State private var folder = ""
    @State private var page = 1

    var body: some View {
        Form {
            Section {
                if rules.isEmpty {
                    Text("No rules yet").foregroundStyle(.secondary)
                }
                ForEach(rules) { rule in
                    let words = Self.words(rule)
                    HStack {
                        Text(words.what)
                        Spacer()
                        Label(words.place, systemImage: words.symbol).foregroundStyle(.secondary)
                        Button("Remove", systemImage: "minus.circle") { rules.removeAll { $0.id == rule.id } }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Remove this rule")
                    }
                    .accessibilityElement(children: .contain)
                }
                Toggle("Send all other new apps to the App Library", isOn: $othersToLibrary)
            } header: {
                Text("Where new apps go")
            } footer: {
                SettingsFooter("When you install apps, choose File New Apps in Sator's menu. It opens a draft with the apps where these rules put them, for you to review and apply. A rule for an app wins over one for its category.")
            }
            Section("Add a rule") {
                Picker("For", selection: $matchesApp) {
                    Text("A category").tag(false)
                    Text("An app").tag(true)
                }
                .pickerStyle(.segmented)
                if matchesApp {
                    AppPicker(model: model, app: $app)
                } else {
                    Picker("Category", selection: $category) {
                        ForEach(FilingRule.categories, id: \.self) { Text($0).tag($0) }
                    }
                }
                Picker("Put it", selection: $destinationKind) {
                    Text("In a folder").tag(0)
                    Text("On a page").tag(1)
                    Text("In the App Library").tag(2)
                }
                if destinationKind == 0 {
                    TextField("Folder", text: $folder, prompt: Text("New or existing folder"))
                } else if destinationKind == 1 {
                    Stepper("Page \(page)", value: $page, in: 1...15)
                }
                HStack {
                    Spacer()
                    Button("Add Rule", action: add).disabled(!canAdd)
                }
            }
        }
        .settingsTab(scrolls: rules.count > 6)
        .onChange(of: rules) { FilingRule.save(rules) }
    }

    private var canAdd: Bool {
        (!matchesApp || !app.isEmpty) && (destinationKind != 0 || !folder.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func add() {
        let match: FilingRule.Match = matchesApp
            ? .app(bundleID: app, name: model.installed.values.joined().first { $0.bundleID == app }?.name ?? app)
            : .category(category)
        let destination: FilingRule.Destination = switch destinationKind {
        case 0: .folder(folder.trimmingCharacters(in: .whitespaces))
        case 1: .page(page)
        default: .appLibrary
        }
        // An app's rule is replaced even if its name changed since.
        rules.removeAll { rule in
            if case .app(let old, _) = rule.match, case .app(let new, _) = match { old == new } else { rule.match == match }
        }
        rules.append(FilingRule(match: match, destination: destination))
    }

    private static func words(_ rule: FilingRule) -> (what: String, place: String, symbol: String) {
        let what = switch rule.match {
        case .category(let name): "\(name) apps"
        case .app(_, let name): name
        }
        return switch rule.destination {
        case .folder(let name): (what, name, "folder")
        case .page(let number): (what, "Page \(number)", "square.grid.3x3")
        case .appLibrary: (what, "App Library", "square.stack")
        }
    }
}

private struct AIClientSettings: View {
    let model: AppModel
    @AppStorage(MCPServer.enabledKey) private var allowsAIClients = false

    /// The helper AI clients start; it relays to this copy of Sator.
    private let helper = Bundle.main.bundleURL.appending(path: "Contents/MacOS/sator-mcp").path

    private var claudeCommand: String {
        "claude mcp add --scope user sator -- '\(helper)'"
    }

    var body: some View {
        Form {
            Section {
                Toggle("Allow AI clients", isOn: $allowsAIClients)
                if allowsAIClients, model.otherCopyAnswersAIClients {
                    Label("Another copy of Sator is open and answers AI clients. This one takes over when that one quits.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .symbolRenderingMode(.multicolor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                SettingsFooter("Claude, Codex and other MCP clients on this Mac can read your Home Screens and their history, and edit a draft. Only you can apply a draft to the device, in Sator's window. A client sends what it reads, icons included, to its AI provider.")
            }
            Section {
                command("Claude Code", "Run this in Terminal", claudeCommand)
                command("Other MCP clients", "Add a local (stdio) server that runs this", helper)
            } header: {
                Text("Connect a client")
            }
            .disabled(!allowsAIClients)
        }
        .settingsTab()
    }

    private func command(_ client: String, _ steps: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                CopyButton(text: text)
            } label: {
                Text(client)
                Text(steps)
            }
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6, style: .continuous))
        }
        .padding(.vertical, 2)
    }
}

/// Copies text, and says so for a moment.
private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
