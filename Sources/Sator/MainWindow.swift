import DeviceService
import LayoutEngine
import Store
import SwiftUI

struct MainWindow: View {
    @Bindable var model: AppModel

    var body: some View {
        let columns = Binding<NavigationSplitViewVisibility>(
            get: { model.showsSidebar ? .all : .detailOnly },
            set: { model.showsSidebar = $0 != .detailOnly })
        NavigationSplitView(columnVisibility: columns) {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 240, ideal: 290)
                .disabled(model.draft != nil)
                // The history can't be used while editing, so it has no button to show it then.
                .toolbar(removing: model.draft != nil ? .sidebarToggle : nil)
        } detail: {
            detail
                .inspector(isPresented: $model.showsInspector) { inspector }
        }
        // The backdrop goes on under the toolbar.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        // History can't be used while editing, so the pages get its room.
        .onChange(of: model.draft == nil, initial: true) { _, browsing in
            withAnimation { model.showsSidebar = browsing }
        }
        // The close button's dot, as for a document with unsaved changes.
        .background(WindowEdited(edited: model.draft?.hasChanges == true))
        .toolbar {
            if let draft = model.draft {
                EditorToolbar(model: model, draft: draft)
            } else {
                BrowseToolbar(model: model)
            }
            ToolbarItem {
                Toggle(model.draft == nil ? "Changes" : "App Library", systemImage: "sidebar.trailing", isOn: $model.showsInspector)
                    .help(model.draft == nil ? "Show what changed since the snapshot before (⌃⌘I)" : "Show the apps not on the Home Screen (⌃⌘I)")
                    // A toolbar item keeps its first name otherwise.
                    .id(model.draft == nil)
            }
        }
        .sheet(item: $model.applying) { session in
            ApplySheet(model: model, session: session)
        }
        .confirmationDialog("Discard your changes to \(model.draft.map { model.name(of: $0.udid) } ?? "the layout")?",
                            isPresented: $model.confirmingDiscard) {
            Button("Discard Changes", role: .destructive) { model.discardDraft() }
        } message: {
            Text("Its Home Screen stays as it is now.")
        }
        .confirmationDialog("Keep your changes to \(model.draft.map { model.name(of: $0.udid) } ?? "the layout") for later?",
                            isPresented: $model.confirmingQuit) {
            Button("Keep for Later") { model.keepDraftAndQuit() }
                .keyboardShortcut(.defaultAction)
            Button("Discard and Quit", role: .destructive) {
                model.discardDraft()
                NSApplication.shared.terminate(nil)
            }
        } message: {
            Text("They haven't been applied yet. Kept, they open again the next time Sator starts.")
        }
        .sheet(isPresented: $model.showsHelp) { HelpSheet(isPresented: $model.showsHelp) }
        .alert(model.fileError ?? "", isPresented: Binding(get: { model.fileError != nil },
                                                          set: { if !$0 { model.fileError = nil } })) {
            Button("OK") {}
        }
        .alert("Sator needs Full Disk Access to sort by most used", isPresented: $model.needsFullDiskAccess) {
            Button("Open System Settings") { AppUsage.openFullDiskAccessSettings() }
                .keyboardShortcut(.defaultAction)
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("macOS keeps the history of the apps you open behind it. Turn on Sator under Full Disk Access, then open Sator again. Sator reads that history only when you arrange by the apps you use, and keeps none of it.")
        }
        .sheet(isPresented: Binding(get: { model.smartFolders != nil && model.draft != nil },
                                    set: { if !$0 { model.smartFolders?.cancel(); model.smartFolders = nil } })) { smartFoldersSheet }
        .sheet(isPresented: Binding(get: { model.smartArrange != nil && model.draft != nil },
                                    set: { if !$0 { model.smartArrange?.cancel(); model.smartArrange = nil } })) { smartArrangeSheet }
        .alert("Your kept changes couldn't be opened", isPresented: Binding(get: { model.keptDraftProblem != nil },
                                                                         set: { if !$0 { model.keptDraftProblem = nil } })) {
            Button("Discard Them", role: .destructive) { model.discardKeptDraft() }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text((model.keptDraftProblem ?? "") + " Not Now keeps them, and Sator tries again the next time it starts.")
        }
    }

    private var detail: some View {
        Group {
            if let draft = model.draft {
                EditorView(model: model, draft: draft)
            } else if let snapshot = model.selectedSnapshot {
                SnapshotView(model: model, snapshot: snapshot)
            } else {
                ContentUnavailableView {
                    Label {
                        Text("No Home Screen yet")
                    } icon: {
                        Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 128, height: 128)
                    }
                } description: {
                    Text("Connect an iPhone with a cable, or wait for one paired for Wi-Fi.")
                }
            }
        }
    }

    private var inspector: some View {
        Group {
            if let draft = model.draft {
                LibraryTray(model: model, draft: draft)
            } else if let snapshot = model.selectedSnapshot {
                ChangesView(model: model, snapshot: snapshot)
            }
        }
        // Opaque: pages scrolled under the inspector shouldn't show through.
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Stage(ambient: (model.draft?.udid ?? model.selectedSnapshot?.udid).flatMap { model.assets.ambients[$0] }) }
        // Wide enough for the toolbar items above it: items that spill out of the inspector's part
        // of the toolbar don't get clicks.
        .inspectorColumnWidth(min: 250, ideal: 270)
    }

    @ViewBuilder private var smartFoldersSheet: some View {
        if let run = model.smartFolders, let draft = model.draft {
            SmartFoldersSheet(model: model, draft: draft, run: run)
        }
    }

    @ViewBuilder private var smartArrangeSheet: some View {
        if let run = model.smartArrange, let draft = model.draft {
            SmartArrangeSheet(model: model, draft: draft, run: run)
        }
    }

    private var title: String {
        if let draft = model.draft { return "Editing \(model.name(of: draft.udid))" }
        return model.selectedSnapshot.map { model.name(of: $0.udid) } ?? "Sator"
    }

    private var subtitle: String {
        if let draft = model.draft { return "From \(draft.baseDate.formatted(date: .abbreviated, time: .shortened))" }
        guard let snapshot = model.selectedSnapshot else { return "" }
        return "\(snapshot.date.formatted(date: .abbreviated, time: .shortened)) · \(sourceWords(snapshot.source))"
    }
}

/// Every button stays in place from one snapshot to the next, disabled when it doesn't apply.
/// Edit Layout, the main action, has its name and sits by the title, where the editor's tools
/// go: over the inspector, only the inspector's part of the toolbar takes clicks.
private struct BrowseToolbar: ToolbarContent {
    let model: AppModel

    var body: some ToolbarContent {
        if let snapshot = model.selectedSnapshot {
            ToolbarItem(placement: .principal) {
                let edit = Button("Edit Layout", systemImage: "square.and.pencil") { model.startEditing(snapshot) }
                    .labelStyle(.titleAndIcon)
                    .help(editHelp(snapshot))
                // Prominent only when it can be used: a disabled prominent button stays blue.
                if model.canEdit(snapshot) {
                    edit.buttonStyle(.borderedProminent)
                } else {
                    edit.disabled(true)
                }
            }
        }
        ToolbarItemGroup {
            if let snapshot = model.selectedSnapshot {
                Button("Read Now", systemImage: "arrow.clockwise") { model.read(snapshot.udid) }
                    .disabled(!model.isConnected(snapshot.udid) || model.isReading(snapshot.udid))
                    .help(model.isConnected(snapshot.udid) ? "Read the Home Screen now (⌘R)" : "Connect the \(model.noun(snapshot.udid)) to read it")
                Button("Restore…", systemImage: "clock.arrow.circlepath") { model.reviewRestore(snapshot) }
                    .disabled(!model.canRestore(snapshot))
                    .help(restoreHelp(snapshot))
                Button("Export…", systemImage: "square.and.arrow.up") { model.export(snapshot) }
                    .help("Save this layout to a file (⇧⌘E)")
            }
            Button("Import…", systemImage: "square.and.arrow.down") { model.importLayout() }
                .help("Add a layout file to the history (⌘O)")
        }
    }

    private func editHelp(_ snapshot: Snapshot) -> String {
        if !model.layouts.canWrite(snapshot) { return "This file doesn't say which device it's from, so it can't be written to one" }
        if !model.knowsGrid(snapshot.udid) { return "Connect the device once, so Sator knows the size of its grid" }
        return "Arrange this layout, then apply it to the \(model.noun(snapshot.udid)) (⌘E)"
    }

    private func restoreHelp(_ snapshot: Snapshot) -> String {
        if !model.layouts.canWrite(snapshot) { return "This file doesn't say which device it's from, so it can't be written to one" }
        if model.layouts.isLatestRead(snapshot) { return "This is the layout the \(model.noun(snapshot.udid)) has now" }
        if !model.isConnected(snapshot.udid) { return "Connect the \(model.noun(snapshot.udid)) to restore this layout" }
        return "Put this layout back on the \(model.noun(snapshot.udid))"
    }
}

/// How a device is connected, in words.
func connectionStatus(_ info: DeviceInfo) -> String {
    info.transports.contains(.usb) ? "Connected by cable" : "Connected over Wi-Fi"
}

/// How a snapshot got here, in words. Reads are stored by transport; both kinds of Wi-Fi read the same.
func sourceWords(_ source: String) -> String {
    switch source {
    case "USB": "Read by cable"
    case "Wi-Fi", "Wi-Fi sync": "Read over Wi-Fi"
    default: source
    }
}

private struct EditorToolbar: ToolbarContent {
    let model: AppModel
    let draft: Draft

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            Button("Undo", systemImage: "arrow.uturn.backward") { draft.undo() }
                .disabled(!draft.canUndo)
                .help("Undo (⌘Z)")
            Button("Redo", systemImage: "arrow.uturn.forward") { draft.redo() }
                .disabled(!draft.canRedo)
                .help("Redo (⇧⌘Z)")
            Button("New Folder", systemImage: "folder.badge.plus") { model.makeFolder(from: draft.orderedSelection, draft: draft) }
                .help("Put the selected apps in a new folder (⇧⌘N). Click an app to select it, ⌘-click to add more.")
                .disabled(draft.selection.isEmpty)
            Menu {
                ArrangeEveryPage(model: model, draft: draft)
                Divider()
                MoveToPageMenu(ids: draft.orderedSelection, draft: draft)
                    .disabled(draft.selection.isEmpty)
                Button("Move Selection to Parking") { model.park(draft.orderedSelection, draft: draft) }
                    .disabled(draft.selection.isEmpty)
                Button("Move Selection to App Library") { model.moveToLibrary(draft.orderedSelection, draft: draft) }
                    .disabled(draft.selection.isEmpty)
            } label: {
                Label("Arrange", systemImage: "wand.and.stars")
            }
            .labelStyle(.titleAndIcon)
            .accessibilityLabel("Arrange")
            .help("Say how you want it, sort pages, make folders, or move the selection")
            Button("Sator Help", systemImage: "questionmark.circle") { model.showsHelp = true }
                .help("How editing works (⌘?)")
        }
        ToolbarItemGroup {
            Button("Discard") { model.requestDiscard() }
                .help("Stop editing and drop the changes")
            if model.canReview(draft) {
                Button("Review Changes…") { model.reviewDraft() }
                    .buttonStyle(.borderedProminent)
                    .help("See what changes, then apply it to the \(model.noun(draft.udid)) (⌘↩)")
            } else {
                Button("Review Changes…") {}
                    .disabled(true)
                    .help(model.isConnected(draft.udid) ? "Make a change to review it" : "Connect the \(model.noun(draft.udid)) to apply")
            }
        }
    }
}

private struct Sidebar: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.selection }, set: { model.select($0) })) {
            if let error = model.layouts.historyError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            ForEach(model.deviceEntries) { device in
                Section {
                    ForEach(model.layouts.history[device.udid] ?? [], id: \.persistentModelID) { snapshot in
                        SnapshotRow(snapshot: snapshot, fingerprint: model.layouts.fingerprint(of: snapshot), diff: model.layouts.diff(for: snapshot),
                                    gapsChanged: !model.layouts.gapChanges(for: snapshot).isEmpty)
                            .tag(snapshot.persistentModelID)
                    }
                } header: {
                    DeviceHeader(model: model, device: device)
                }
            }
        }
    }
}

private struct DeviceHeader: View {
    let model: AppModel
    let device: DeviceEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: model.isPad(device.udid) ? "ipad" : "iphone")
                    .font(.title2)
                    .foregroundStyle(device.info == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name).font(.headline).foregroundStyle(.primary)
                    HStack(spacing: 5) {
                        StatusDot(isOn: device.info != nil)
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.isReading(device.udid) {
                    ProgressView().controlSize(.small)
                } else if device.info != nil {
                    Button("Read Now", systemImage: "arrow.clockwise") { model.read(device.udid) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Read the Home Screen now")
                }
            }
            if let info = device.info, info.usbDevice != nil, !info.isPairedForWiFi {
                Button(model.pairing.contains(device.udid) ? "Pairing…" : "Pair for Wi-Fi") {
                    model.pairForWiFi(device.udid)
                }
                .controlSize(.small)
                .disabled(model.pairing.contains(device.udid))
            }
            if let error = model.pairingErrors[device.udid] {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if device.info != nil, case .failed(let message) = model.reads[device.udid] {
                Text(message).font(.caption).foregroundStyle(.red).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .textCase(nil)
        .padding(.vertical, 4)
        // The grid its snapshots' pictures are drawn on.
        .task { await model.assets.load(device.udid) }
    }

    private var status: String {
        device.info.map(connectionStatus) ?? "Not connected"
    }
}

private struct SnapshotRow: View {
    let snapshot: Snapshot
    let fingerprint: Fingerprint?
    let diff: LayoutDiff?
    let gapsChanged: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let fingerprint {
                FingerprintView(fingerprint: fingerprint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.date, format: Calendar.current.isDateInToday(snapshot.date)
                     ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute())
                Text(sourceWords(snapshot.source)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ChangeCounts(diff: diff, gapsChanged: gapsChanged)
        }
        .padding(.vertical, 2)
    }
}

private struct ChangeCounts: View {
    let diff: LayoutDiff?
    let gapsChanged: Bool

    var body: some View {
        HStack(spacing: 4) {
            if let diff {
                let counts = counts(diff)
                ForEach(counts, id: \.mark) { count in
                    HStack(spacing: 2) {
                        Image(systemName: count.mark.symbol).imageScale(.small).foregroundStyle(count.mark.color)
                        Text("\(count.number)")
                    }
                    .fontWeight(.semibold)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(count.mark.color.opacity(0.18), in: .capsule)
                }
                if counts.isEmpty {
                    Text(!diff.movedPages.isEmpty ? "Pages moved" : !diff.reordered.isEmpty ? "Reordered"
                         : gapsChanged ? "Gaps changed" : "No changes")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("First").foregroundStyle(.secondary)
            }
        }
        .font(.caption.monospacedDigit())
        .help(diff.map(summary) ?? "The first snapshot of this device")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(diff.map(summary) ?? "First snapshot")
    }

    private struct Count {
        let mark: ChangeMark
        let number: Int
        let words: String
    }

    private func counts(_ diff: LayoutDiff) -> [Count] {
        let kinds: [(ChangeMark, String)] = [
            (.added, "added"), (.removed, "removed"), (.moved, "moved"), (.resized, "resized"), (.renamed, "renamed"),
        ]
        return kinds.compactMap { mark, words in
            let number = diff.changes.count { ChangeMark($0.kind) == mark }
            return number > 0 ? Count(mark: mark, number: number, words: words) : nil
        }
    }

    private func summary(_ diff: LayoutDiff) -> String {
        let counts = counts(diff)
        if counts.isEmpty {
            if !diff.movedPages.isEmpty { return "Pages moved since the snapshot before" }
            if !diff.reordered.isEmpty { return "The order changed" }
            return gapsChanged ? "Only the gaps changed" : "No apps, folders, widgets or pages changed"
        }
        return counts.map { "\($0.number) \($0.words)" }.joined(separator: ", ")
    }
}

/// A snapshot's pages side by side, changed items outlined.
private struct SnapshotView: View {
    let model: AppModel
    let snapshot: Snapshot
    @AppStorage("showsAppNames") private var showsAppNames = false

    var body: some View {
        if let layout = model.layouts.layout(of: snapshot) {
            let geometry = ScreenGeometry(metrics: model.assets.metrics[snapshot.udid] ?? .phone)
            let diff = model.layouts.diff(for: snapshot)
            VStack(alignment: .leading, spacing: 0) {
                Text(layout.summary.styledWords)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                pages(layout, geometry: geometry, diff: diff)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { Stage(ambient: model.assets.ambients[snapshot.udid]) }
            .task(id: snapshot.udid) { await model.assets.load(snapshot.udid) }
        } else {
            ContentUnavailableView("Can't open this snapshot", systemImage: "exclamationmark.triangle")
        }
    }

    private func pages(_ layout: LayoutEngine.Layout, geometry: ScreenGeometry, diff: LayoutDiff?) -> some View {
        GeometryReader { proxy in
            let scale = DeviceBody.scale(toFit: proxy.size.height - 68, geometry)
            let context = RenderContext(
                layout: layout, appNames: model.appNames(layout, on: snapshot.udid), geometry: geometry, scale: scale,
                wallpaper: model.assets.wallpapers[snapshot.udid],
                source: IconSource(
                    assets: model.assets, udid: snapshot.udid,
                    fetches: model.isConnected(snapshot.udid) && model.layouts.isLatestRead(snapshot),
                    epoch: model.assets.epochs[snapshot.udid] ?? 0),
                highlights: diff?.marks() ?? [:],
                pins: model.layouts.pins(of: snapshot),
                showsNames: showsAppNames)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 28) {
                    ForEach(layout.pages.indices, id: \.self) { page in
                        VStack(spacing: 12) {
                            PageView(page: page, context: context)
                                .modifier(DeviceBody(geometry: geometry, scale: scale))
                            Text("Page \(page + 1)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(20)
            }
        }
    }
}

/// Changes since the previous snapshot, by page.
private struct ChangesView: View {
    let model: AppModel
    let snapshot: Snapshot

    var body: some View {
        if let diff = model.layouts.diff(for: snapshot), let previous = model.layouts.previous(of: snapshot) {
            let gaps = model.layouts.gapChanges(for: snapshot)
            let groups = changeGroups(diff)
                + (gaps.isEmpty ? [] : [ChangeGroup(id: 20_000, title: "Gaps", lines: gaps.map { .init(symbol: "pin", color: .secondary, text: $0) })])
            if groups.isEmpty {
                ContentUnavailableView("No changes", systemImage: "equal.circle",
                                       description: Text("The same as the snapshot from \(previous.date.formatted(date: .abbreviated, time: .shortened))."))
            } else {
                list(groups, since: previous)
            }
        } else {
            ContentUnavailableView("First snapshot", systemImage: "clock",
                                   description: Text("Changes show from the next read on."))
        }
    }

    private func list(_ groups: [ChangeGroup], since previous: Snapshot) -> some View {
        let items = (model.layouts.layout(of: previous)?.itemsByIdentity ?? [:])
            .merging(model.layouts.layout(of: snapshot)?.itemsByIdentity ?? [:]) { $1 }
        let source = IconSource(assets: model.assets, udid: snapshot.udid,
                                fetches: model.isConnected(snapshot.udid) && model.layouts.isLatestRead(snapshot),
                                epoch: model.assets.epochs[snapshot.udid] ?? 0)
        return List {
            Text("Since \(previous.date.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(groups) { group in
                Section(group.title) {
                    // Ids of its own for each row: a list mixes up rows that share one, across sections too.
                    ForEach(group.lines.indices.map { "\(group.id).\($0)" }.enumerated(), id: \.element) { index, _ in
                        ChangeLine(line: group.lines[index], items: items, source: source)
                    }
                }
            }
        }
    }
}

/// Sets the window's edited dot.
private struct WindowEdited: NSViewRepresentable {
    let edited: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let edited = edited
        // The view joins its window after this first runs.
        DispatchQueue.main.async { view.window?.isDocumentEdited = edited }
    }
}
