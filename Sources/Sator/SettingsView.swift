import AppKit
import LayoutEngine
import SwiftUI

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings(model: model) }
            Tab("New Apps", systemImage: "tray.and.arrow.down") { NewAppSettings(model: model) }
            Tab("AI Clients", systemImage: "sparkles") { AIClientSettings(model: model) }
            if model.license.isRequired {
                Tab("License", systemImage: "key") { LicenseSettings(license: model.license) }
            }
        }
    }
}

private struct GeneralSettings: View {
    let model: AppModel
    @AppStorage(BackgroundSettings.intervalKey) private var interval = BackgroundSettings.defaultInterval
    @AppStorage(BackgroundSettings.exportFolderKey) private var exportFolder = ""
    @AppStorage(BackgroundSettings.lastExportKey) private var lastExport: Double = 0

    var body: some View {
        Form {
            Section("Checks") {
                Picker("Read connected devices", selection: $interval) {
                    ForEach(BackgroundSettings.intervals, id: \.self) { minutes in
                        Text(Self.words(minutes)).tag(minutes)
                    }
                }
                Text("Sator reads each connected iPhone and iPad this often, over Wi-Fi or the cable, and when one connects. It keeps a snapshot when the layout changed. The menu bar icon shows a mark when apps were added or deleted or pages changed. Checks only read; nothing is written to a device.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Nightly export") {
                LabeledContent("Folder") {
                    Text(exportFolder.isEmpty ? "Off" : (exportFolder as NSString).abbreviatingWithTildeInPath)
                        .truncationMode(.middle)
                        .lineLimit(1)
                }
                HStack {
                    Button("Choose…") { choose() }
                    if !exportFolder.isEmpty {
                        Button(model.background.isExporting ? "Exporting…" : "Export Now") { model.background.exportLatest(to: URL(fileURLWithPath: exportFolder, isDirectory: true)) }
                            .disabled(model.background.isExporting)
                        Button("Turn Off") {
                            exportFolder = ""
                            model.background.exportProblem = nil
                        }
                    }
                }
                Text("Each night, from 3 a.m. or the first check after, the latest layout of each device is copied to this folder as a file Sator can import, such as onto a share on a server.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = model.background.exportProblem {
                    Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                } else if lastExport > 0, !exportFolder.isEmpty {
                    Text("Last exported \(Date(timeIntervalSinceReferenceDate: lastExport).formatted(date: .abbreviated, time: .shortened)).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 430)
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
                Text("New apps show in the menu. File New Apps opens a draft with them where these rules send them, for you to review and apply. A rule for an app wins over one for its App Store category.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if rules.isEmpty {
                    Text("No rules yet.").foregroundStyle(.secondary)
                }
                ForEach(rules) { rule in
                    HStack {
                        Text(Self.words(rule))
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") { rules.removeAll { $0.id == rule.id } }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                }
                Toggle("Apps no rule matches go to the App Library", isOn: $othersToLibrary)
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
                    TextField("Folder", text: $folder, prompt: Text("Its name; made if it isn't there"))
                } else if destinationKind == 1 {
                    Stepper("Page \(page)", value: $page, in: 1...15)
                }
                Button("Add Rule", action: add).disabled(!canAdd)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 520)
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

    static func words(_ rule: FilingRule) -> String {
        let what = switch rule.match {
        case .category(let name): "\(name) apps"
        case .app(_, let name): name
        }
        let place = switch rule.destination {
        case .folder(let name): "the \(name) folder"
        case .page(let number): "page \(number)"
        case .appLibrary: "the App Library"
        }
        return "\(what) go to \(place)"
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
                Text("Claude, Codex and other MCP clients on this Mac can read your Home Screens and their history, and edit a draft. Only you can apply a draft to the device, from this window. A client sends what it reads, icons included, to its AI provider.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if allowsAIClients, model.otherCopyAnswersAIClients {
                    Label("Another copy of Sator is open and answers AI clients. This one takes over when that one quits.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .symbolRenderingMode(.multicolor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section("Claude Code") {
                command(claudeCommand)
            }
            Section("Other MCP clients") {
                Text("Add a local (stdio) server that runs:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                command(helper)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 560, height: allowsAIClients && model.otherCopyAnswersAIClients ? 470 : 412)
    }

    private func command(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }
}
