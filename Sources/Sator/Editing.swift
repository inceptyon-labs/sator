import AppKit
import DeviceService
import Foundation
import LayoutEngine
import OSLog
import Store

private let log = Logger(subsystem: "com.inceptyon.sator", category: "editing")

enum ArrangeOrder {
    case name, color, category, usage
}

extension AppModel {
    // MARK: - drafts

    func startEditing(_ snapshot: Snapshot) {
        guard canEdit(snapshot), let metrics = assets.metrics[snapshot.udid], let layout = layouts.layout(of: snapshot) else { return }
        draft = Draft(udid: snapshot.udid, base: layout, baseDate: snapshot.date,
                      pins: layouts.pins(of: snapshot), metrics: metrics)
        loadInstalled(snapshot.udid)
    }

    /// Discards at once when nothing changed, and asks first otherwise.
    func requestDiscard() {
        guard let draft else { return }
        if draft.hasChanges { confirmingDiscard = true } else { discardDraft() }
    }

    func discardDraft() {
        draft = nil
    }

    /// A draft with changes asks first, in the window, whether to keep it for the next launch.
    /// A write in progress finishes first: quitting could stop it before it's read back.
    func shouldQuit() -> Bool {
        if let applying, case .applying = applying.phase {
            NotificationCenter.default.post(name: .showMainWindow, object: nil)
            return false
        }
        guard draft?.hasChanges == true else { return true }
        confirmingQuit = true
        NotificationCenter.default.post(name: .showMainWindow, object: nil)
        return false
    }

    /// Saves the draft beside the history and quits. It opens again on the next launch.
    func keepDraftAndQuit() {
        guard let draft else { return }
        do {
            try FileManager.default.createDirectory(at: SavedDraft.url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try draft.saved.data().write(to: SavedDraft.url, options: .atomic)
        } catch {
            fileError = "The changes couldn't be kept: \(error.localizedDescription)"
            log.error("saving the draft failed: \(String(describing: error), privacy: .public)")
            return
        }
        self.draft = nil
        NSApplication.shared.terminate(nil)
    }

    func isPad(_ udid: String) -> Bool {
        // Until its grid has been read, its name is the only hint.
        assets.metrics[udid]?.isPad ?? name(of: udid).contains("iPad")
    }

    /// The device's grid, or a typical one to draw it with until its own has been read.
    func grid(of udid: String) -> HomeScreenMetrics {
        assets.metrics[udid] ?? (isPad(udid) ? .pad : .phone)
    }

    /// What to call a device in a sentence.
    func noun(_ udid: String) -> String {
        isPad(udid) ? "iPad" : "phone"
    }

    /// Whether the device has said how big its grid is. Without that an iPad would pass for an iPhone.
    func knowsGrid(_ udid: String) -> Bool {
        assets.metrics[udid] != nil
    }

    func canEdit(_ snapshot: Snapshot) -> Bool {
        draft == nil && layouts.canWrite(snapshot) && knowsGrid(snapshot.udid)
    }

    /// Any snapshot but the device's latest can be put back while the device is connected.
    func canRestore(_ snapshot: Snapshot) -> Bool {
        draft == nil && layouts.canWrite(snapshot) && isConnected(snapshot.udid) && !layouts.isLatestRead(snapshot)
    }

    func canReview(_ draft: Draft) -> Bool {
        draft.hasChanges && isConnected(draft.udid)
    }

    /// Reads the phone's installed apps for the App Library. Wi-Fi can drop for a moment while
    /// the phone still shows as connected, so a failed read is tried twice more, 2 and 4 s
    /// later, before it says so.
    func loadInstalled(_ udid: String) {
        guard isConnected(udid) else { return }
        installedErrors[udid] = nil
        Task {
            for attempt in 0..<3 {
                do {
                    installed[udid] = try await devices.installedApps(udid)
                    installedRetrying.remove(udid)
                    return
                } catch {
                    log.error("installed apps of \(udid, privacy: .public) failed (try \(attempt + 1)): \(String(describing: error), privacy: .public)")
                    // Gone, the App Library says to connect it, and it's read again when it's back.
                    // Still there after the third try, it says why.
                    guard isConnected(udid), attempt < 2 else {
                        installedRetrying.remove(udid)
                        if isConnected(udid) { installedErrors[udid] = Problem(error, while: .reading, on: noun(udid)).message }
                        return
                    }
                    installedRetrying.insert(udid)
                    try? await Task.sleep(for: .seconds(2 << attempt))
                }
            }
        }
    }

    /// Installed apps that aren't on the Home Screen or in Parking, by name.
    func libraryApps(_ draft: Draft) -> [InstalledApp]? {
        guard let apps = installed[draft.udid] else { return nil }
        let placed = draft.layout.appIDs
        return apps.filter { $0.isShownInLibrary && !placed.contains($0.bundleID) }
            .sorted { ($0.name ?? $0.bundleID).localizedStandardCompare($1.name ?? $1.bundleID) == .orderedAscending }
    }

    /// App names from the layout and the installed apps.
    func appNames(_ draft: Draft) -> [String: String] {
        appNames(draft.base, on: draft.udid)
    }

    /// The names in a layout, and the installed apps' for ones it has no name for, such as a widget's app.
    func appNames(_ layout: Layout, on udid: String) -> [String: String] {
        var names = layout.appNames
        for app in installed[udid] ?? [] where names[app.bundleID] == nil {
            names[app.bundleID] = app.name
        }
        return names
    }

    func title(_ entry: EditableLayout.Entry, in draft: Draft) -> String {
        draft.base.title(of: entry.written, appNames: appNames(draft))
    }

    // MARK: - drag and drop

    @discardableResult
    func drop(_ strings: [String], on draft: Draft, at target: EditableLayout.Target) -> Bool {
        guard let payload = strings.lazy.compactMap(DragPayload.init).first else { return false }
        switch payload {
        case .entries(let ids):
            return draft.edit { try $0.move(ids, to: target) }
        case .library(let bundleIDs):
            let items = libraryItems(bundleIDs, draft: draft)
            return draft.edit { try $0.add(items, to: target) }
        case .page:
            return false
        }
    }

    /// Why a drop of `payload` there would be refused, worked out on a copy while the drag is
    /// over it; nil when it would go through.
    func refusal(of payload: DragPayload?, at target: EditableLayout.Target, draft: Draft) -> String? {
        var copy = draft.layout
        do {
            switch payload {
            case .entries(let ids)?: try copy.move(ids, to: target)
            case .library(let bundleIDs)?: try copy.add(libraryItems(bundleIDs, draft: draft), to: target)
            case .page?, nil: return nil
            }
        } catch {
            return "\(error)"
        }
        return nil
    }

    /// A drop on the middle of an item, as on the phone: onto a folder it goes in, and apps
    /// dropped on an app or web clip make a folder with it, which opens to be named.
    @discardableResult
    func drop(_ strings: [String], on draft: Draft, onto id: Int) -> Bool {
        guard let entry = draft.layout.entry(id),
              let payload = strings.lazy.compactMap(DragPayload.init).first else { return false }
        if entry.isFolder { return drop(strings, on: draft, at: .end(.folder(id, page: nil))) }
        switch payload {
        case .entries(let ids):
            guard !ids.contains(id) else { return false }
            guard entry.isIcon, ids.allSatisfy({ draft.layout.entry($0)?.isIcon == true }) else {
                return drop(strings, on: draft, at: .before(id))
            }
            return makeFolder(onto: id, draft: draft) { _ in ids }
        case .library(let bundleIDs):
            guard entry.isIcon else { return drop(strings, on: draft, at: .before(id)) }
            let items = libraryItems(bundleIDs, draft: draft)
            return makeFolder(onto: id, draft: draft) { try $0.add(items, to: .end(.parked)) }
        case .page:
            return false
        }
    }

    /// A folder of an item and what was dropped on it, opened to be named. `dropped` returns
    /// the ids of the dropped items, once they're in the layout.
    private func makeFolder(onto id: Int, draft: Draft, dropped: (inout EditableLayout) throws -> [Int]) -> Bool {
        let pinnedCell = draft.layout.pages.contains { $0.pins[id] != nil } ? draft.layout.cell(of: id) : nil
        var folder: Int?
        let done = draft.edit { layout in
            let ids = try dropped(&layout)
            folder = try layout.makeFolder(named: "Folder", from: [id] + ids, at: id)
        }
        if done, let folder {
            draft.open(folder: folder)
            if let pinnedCell, draft.layout.cell(of: folder) != pinnedCell {
                draft.message = "Folders can't sit apart, so the folder went to the first free spot on the page."
            }
        }
        return done
    }

    /// A new folder of the selected apps, opened to be named.
    func makeFolder(from ids: [Int], draft: Draft) {
        var folder: Int?
        if draft.edit({ folder = try $0.makeFolder(named: "Folder", from: ids) }), let folder {
            draft.open(folder: folder)
        }
    }

    func libraryItems(_ bundleIDs: [String], draft: Draft) -> [Item] {
        let apps = installed[draft.udid] ?? []
        return bundleIDs.map { id in Item.app(id, offloaded: apps.first { $0.bundleID == id }?.isOffloaded ?? false) }
    }

    @discardableResult
    func dropOnLibrary(_ strings: [String], draft: Draft) -> Bool {
        guard case .entries(let ids)? = strings.lazy.compactMap(DragPayload.init).first else { return false }
        return moveToLibrary(ids, draft: draft)
    }

    /// Takes apps, and folders of apps, off the Home Screen; at Apply they go to the App Library.
    @discardableResult
    func moveToLibrary(_ ids: [Int], draft: Draft) -> Bool {
        let entries = ids.compactMap(draft.layout.entry)
        guard entries.allSatisfy({ $0.appID != nil || ($0.isFolder && $0.contents.allSatisfy { $0.appID != nil }) }) else {
            draft.message = "Only apps go to the App Library. Delete widgets and web clips from their menu."
            return false
        }
        return draft.edit { $0.remove(ids) }
    }

    /// Puts apps, and the apps in folders, in To Delete. At Apply they're deleted from the
    /// phone with their data, after the user confirms.
    @discardableResult
    func deleteApps(_ ids: [Int], draft: Draft) -> Bool {
        let entries = ids.compactMap(draft.layout.entry).flatMap { $0.isFolder ? $0.contents : [$0] }
        if let refusal = deletionRefusal(entries.compactMap(\.appID), draft: draft) {
            draft.message = refusal
            return false
        }
        return draft.edit { try $0.move(ids, to: .end(.toDelete)) }
    }

    @discardableResult
    func deleteLibraryApps(_ bundleIDs: [String], draft: Draft) -> Bool {
        if let refusal = deletionRefusal(bundleIDs, draft: draft) {
            draft.message = refusal
            return false
        }
        let items = libraryItems(bundleIDs, draft: draft)
        return draft.edit { _ = try $0.add(items, to: .end(.toDelete)) }
    }

    @discardableResult
    func dropOnDelete(_ strings: [String], draft: Draft) -> Bool {
        switch strings.lazy.compactMap(DragPayload.init).first {
        case .entries(let ids)?: deleteApps(ids, draft: draft)
        case .library(let bundleIDs)?: deleteLibraryApps(bundleIDs, draft: draft)
        case .page?, nil: false
        }
    }

    /// Apps that come with iOS are deleted on the phone; Sator can't delete them.
    private func deletionRefusal(_ bundleIDs: [String], draft: Draft) -> String? {
        let apps = Dictionary((installed[draft.udid] ?? []).map { ($0.bundleID, $0) }) { first, _ in first }
        return bundleIDs.lazy.compactMap { apps[$0].flatMap(Self.deletionRefusal) }.first
    }

    /// Sator deletes only apps the phone lists as installed by the user.
    static func deletionRefusal(_ app: InstalledApp) -> String? {
        let name = app.name ?? app.bundleID
        if app.isHidden { return "\(name) is a hidden part of iOS, so it can't be deleted. Move it to the App Library instead." }
        switch app.type {
        case .user: return nil
        case .system: return "\(name) comes with iOS, so it can only be deleted on the device."
        case .other, .missing: return "The device doesn't say who installed \(name), so delete it there."
        }
    }

    func park(_ ids: [Int], draft: Draft) {
        guard !ids.isEmpty else { return }
        draft.edit { try $0.move(ids, to: .end(.parked)) }
    }

    // MARK: - arranging

    /// Sorts pages, a folder, the dock or Parking. Widgets and pinned items stay in place.
    func arrange(_ containers: [EditableLayout.Container], by order: ArrangeOrder, draft: Draft) async {
        let entries = containers.flatMap { container -> [EditableLayout.Entry] in
            switch container {
            case .dock: draft.layout.dock
            case .parked: draft.layout.parked
            case .toDelete: draft.layout.toDelete
            case .page(let p): draft.layout.pages.indices.contains(p) ? draft.layout.pages[p].entries : []
            case .folder(let id, _): draft.layout.entry(id)?.contents ?? []
            }
        }
        let revision = draft.revision
        guard let sorted = await ordering(entries, by: order, draft: draft), stillCurrent(draft, revision) else { return }
        draft.edit { layout in
            for container in containers { layout.sort(container, by: sorted) }
        }
    }

    /// Sorts every page's items as one run from the first page. Widgets stay on their pages.
    func sortAcrossPages(by order: ArrangeOrder, draft: Draft) async {
        let entries = draft.layout.pages.flatMap(\.entries).filter { !$0.isWidget }
        let revision = draft.revision
        guard let sorted = await ordering(entries, by: order, draft: draft), stillCurrent(draft, revision) else { return }
        var parked = 0
        draft.edit { parked = $0.sortAcrossPages(by: sorted) }
        if parked > 0 { draft.message = "\(parked) didn't fit and went to Parking." }
    }

    /// How `order` sorts these entries, then by name. Colors need every icon and categories
    /// a lookup, so `draft.busy` says what's loading meanwhile. Nil, with `draft.message` saying
    /// why, when the app use can't be read or the categories can't be looked up.
    func ordering(_ entries: [EditableLayout.Entry], by order: ArrangeOrder,
                  draft: Draft) async -> ((EditableLayout.Entry, EditableLayout.Entry) -> Bool)? {
        let names = Dictionary(entries.map { ($0.id, title($0, in: draft)) }) { first, _ in first }
        func byName(_ a: EditableLayout.Entry, _ b: EditableLayout.Entry) -> Bool {
            (names[a.id] ?? "").localizedStandardCompare(names[b.id] ?? "") == .orderedAscending
        }
        switch order {
        case .name:
            return byName
        case .color:
            let keys = await colorKeys(entries, draft: draft)
            return { a, b in
                let ka = keys[a.id] ?? 9, kb = keys[b.id] ?? 9
                return ka != kb ? ka < kb : byName(a, b)
            }
        case .category:
            guard let categories = await categoryNames(entries, draft: draft) else { return nil }
            return { a, b in
                let ca = categories[a.id] ?? "\u{10FFFF}", cb = categories[b.id] ?? "\u{10FFFF}"
                return ca != cb ? ca.localizedStandardCompare(cb) == .orderedAscending : byName(a, b)
            }
        case .usage:
            guard let counts = await openCounts(entries, draft: draft) else { return nil }
            return { a, b in
                let ca = counts[a.id] ?? 0, cb = counts[b.id] ?? 0
                return ca != cb ? ca > cb : byName(a, b)
            }
        }
    }

    private func colorKeys(_ entries: [EditableLayout.Entry], draft: Draft) async -> [Int: Double] {
        draft.busy = "Sorting by color…"
        defer { draft.busy = nil }
        var keys: [Int: Double] = [:]
        for entry in entries {
            // A folder sorts by its first app.
            guard let icon = entry.isFolder ? entry.contents.first : entry,
                  let id = icon.appID ?? icon.item.raw["displayIdentifier"]?.string else { continue }
            if let image = await assets.icon(draft.udid, id: id, modified: icon.item.raw["iconModDate"]?.date,
                                             fetch: isConnected(draft.udid)) {
                keys[entry.id] = colorKey(image)
            }
        }
        return keys
    }

    /// Nil, with `draft.message` saying why, when the App Store didn't answer for every app.
    private func categoryNames(_ entries: [EditableLayout.Entry], draft: Draft) async -> [Int: String]? {
        draft.busy = "Sorting by App Store category…"
        defer { draft.busy = nil }
        let apps = entries.compactMap(\.appID)
        let found = await categories.categories(for: apps)
        guard apps.allSatisfy(categories.isKnown) else {
            draft.message = CategoryStore.unreachable
            return nil
        }
        var names: [Int: String] = [:]
        for entry in entries {
            names[entry.id] = entry.appID.flatMap { found[$0] } ?? (entry.isFolder ? entry.item.displayName : nil)
        }
        return names
    }

    /// Nil, with `draft.message` saying why, when the app use can't be read.
    private func openCounts(_ entries: [EditableLayout.Entry], draft: Draft) async -> [Int: Int]? {
        draft.busy = "Sorting by most used…"
        defer { draft.busy = nil }
        let opens: [String: Int]
        do {
            opens = try await AppUsage.opens(on: draft.layout.appIDs.union((installed[draft.udid] ?? []).map(\.bundleID)),
                                             isPad: draft.layout.metrics.isPad)
        } catch {
            draft.message = error.message
            needsFullDiskAccess = error == .needsFullDiskAccess
            return nil
        }
        var counts: [Int: Int] = [:]
        for entry in entries {
            // A folder counts all its apps.
            counts[entry.id] = (entry.isFolder ? entry.contents : [entry]).compactMap(\.appID).reduce(0) { $0 + opens[$1, default: 0] }
        }
        return counts
    }

    /// Every page's items from the first page on, as many to a page as fit. Gaps and empty
    /// pages go.
    func fillFromStart(draft: Draft) {
        var parked = 0
        draft.edit { parked = $0.fillFromStart() }
        if parked > 0 { draft.message = "\(parked) didn't fit and went to Parking." }
    }

    /// Takes folders apart. On a page, a folder's apps take its place and what no longer fits
    /// goes onto a new page after it; in the dock or Parking, what doesn't fit goes to Parking.
    func takeApart(_ folderIDs: [Int], draft: Draft) {
        guard !folderIDs.isEmpty else { return }
        var parked = 0
        draft.edit { layout in
            let onPages = Set(folderIDs.filter { if case .page? = layout.spot(of: $0) { true } else { false } })
            parked = layout.takeAppsOutOfFolders(onPages)
            for id in folderIDs where !onPages.contains(id) { parked += layout.dissolve(folder: id) }
        }
        if parked > 0 { draft.message = "\(parked) didn't fit and went to Parking." }
    }

    /// The folders on these pages.
    func folders(on pages: [Int], draft: Draft) -> [Int] {
        pages.flatMap { draft.layout.pages.indices.contains($0) ? draft.layout.pages[$0].entries : [] }
            .filter(\.isFolder).map(\.id)
    }

    /// Moves the offloaded apps, wherever they are, to the App Library.
    func moveOffloadedToLibrary(draft: Draft) {
        let layout = draft.layout
        let ids = (layout.dock + layout.pages.flatMap(\.entries) + layout.parked)
            .flatMap { [$0] + $0.contents }
            .filter { if case .offloadedApp = $0.item.kind { true } else { false } }
            .map(\.id)
        guard !ids.isEmpty else {
            draft.message = "None of the apps on the Home Screen are offloaded."
            return
        }
        draft.edit { $0.remove(ids) }
    }

    /// Keeps page 1 and the dock. The apps on the other pages, folders and all, go to the App
    /// Library; their widgets and web clips go to Parking, to place or let go.
    func keepFirstPageOnly(draft: Draft) {
        let rest = draft.layout.pages.dropFirst().flatMap(\.entries)
        let toLibrary = rest.filter { $0.appID != nil || ($0.isFolder && $0.contents.allSatisfy { $0.appID != nil }) }.map(\.id)
        let toParking = rest.map(\.id).filter { !toLibrary.contains($0) }
        draft.edit { layout in
            layout.remove(toLibrary)
            if !toParking.isEmpty { try layout.move(toParking, to: .end(.parked)) }
            layout.removeEmptyPages()
        }
    }

    /// Puts the apps on each page into folders by App Store category, two or more to a folder.
    /// An app joins a folder of that name already on its page.
    func makeCategoryFolders(pages: [Int], draft: Draft) async {
        let apps = pages.flatMap { draft.layout.pages.indices.contains($0) ? draft.layout.pages[$0].entries : [] }
            .compactMap(\.appID)
        let revision = draft.revision
        draft.busy = "Making folders by App Store category…"
        defer { draft.busy = nil }
        let found = await categories.categories(for: apps)
        guard stillCurrent(draft, revision) else { return }
        guard apps.allSatisfy(categories.isKnown) else {
            draft.message = CategoryStore.unreachable
            return
        }
        guard !found.isEmpty else {
            draft.message = "Couldn't find App Store categories for these apps."
            return
        }
        draft.edit { layout in
            for p in pages where layout.pages.indices.contains(p) {
                let page = layout.pages[p]
                var groups: [(name: String, ids: [Int])] = []
                for entry in page.entries where page.pins[entry.id] == nil {
                    guard let category = entry.appID.flatMap({ found[$0] }) else { continue }
                    if let index = groups.firstIndex(where: { $0.name == category }) {
                        groups[index].ids.append(entry.id)
                    } else {
                        groups.append((category, [entry.id]))
                    }
                }
                for group in groups {
                    if let folder = layout.pages[p].entries.first(where: { $0.isFolder && $0.item.displayName == group.name }) {
                        try layout.move(group.ids, to: .end(.folder(folder.id, page: nil)))
                    } else if group.ids.count >= 2 {
                        try layout.makeFolder(named: group.name, from: group.ids)
                    }
                }
            }
        }
    }

    static let changedMeanwhile = "The layout changed while that was working. Try it again."

    /// Whether a draft is unchanged since work on it started waiting, and not under review.
    func stillCurrent(_ draft: Draft, _ revision: Int) -> Bool {
        guard draft === self.draft, draft.revision == revision, applying == nil else {
            if draft === self.draft { draft.message = Self.changedMeanwhile }
            return false
        }
        return true
    }

    // MARK: - apply

    /// A write or deletions are under way, and another list of changes would take their sheet.
    var isApplying: Bool {
        if let applying, case .applying = applying.phase { true } else { false }
    }

    /// Applying needs a license. Undoing the last write doesn't, so nobody whose license ended
    /// is stuck with its layout.
    func canApply(_ session: ApplySession) -> Bool {
        if license.unlocksApply { return true }
        return if case .restore(let snapshot) = session.source { layouts.isBeforeLastWrite(snapshot) } else { false }
    }

    func reviewDraft() {
        guard let draft, !isApplying else { return }
        let session = ApplySession(udid: draft.udid, source: .draft(draft))
        applying = session
        workflow.prepare(session)
    }

    func reviewRestore(_ snapshot: Snapshot) {
        guard layouts.canWrite(snapshot), !isApplying else { return }
        let session = ApplySession(udid: snapshot.udid, source: .restore(snapshot))
        applying = session
        workflow.prepare(session)
    }
}
