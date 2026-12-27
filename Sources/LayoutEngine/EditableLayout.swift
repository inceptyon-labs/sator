import Foundation

/// A Home Screen being edited. Every item gets an id that stays with it through edits, so a
/// selection or a drag can name it. Folder contents are entries too.
///
/// Edits either succeed whole or throw `EditError` and change nothing.
public struct EditableLayout: Sendable, Hashable {
    public struct Entry: Sendable, Hashable, Identifiable {
        public let id: Int
        /// SpringBoard's dictionary as read. A folder's `iconLists` is rebuilt from `folderPages`.
        public var item: Item
        /// A folder's pages; nil for anything else.
        public var folderPages: [[Entry]]?

        public var isFolder: Bool { folderPages != nil }

        public var isWidget: Bool {
            if case .widget = item.kind { true } else { false }
        }

        /// Apps, offloaded ones included, and web clips: what goes in folders and can be pinned.
        public var isIcon: Bool {
            switch item.kind {
            case .app, .offloadedApp, .webClip: true
            case .folder, .widget, .unknown: false
            }
        }

        /// The size of a widget that can be resized; nil for anything else. A stack's size isn't
        /// offered, since writing one hasn't been tested on a phone.
        public var resizableSize: String? {
            guard case .widget(_, let size) = item.kind, item.raw["elements"] == nil else { return nil }
            return size
        }

        public var appID: String? {
            switch item.kind {
            case .app(let id), .offloadedApp(let id): id
            default: nil
            }
        }

        /// An app that can be deleted. A Safari web app can't: its bundle id is Safari's.
        public var isDeletable: Bool {
            guard let appID else { return false }
            return item.raw["bundleIdentifier"]?.string.map { $0 == appID } ?? true
        }

        /// Entries inside a folder, in order.
        public var contents: [Entry] { folderPages?.flatMap { $0 } ?? [] }

        /// The item as it will be written: a folder with its current contents.
        public var written: Item {
            guard let folderPages else { return item }
            var raw = item.raw
            raw["iconLists"] = .array(folderPages.map { .array($0.map(\.item.value)) })
            return Item(raw: raw)
        }

        /// The id SpringBoard pins an item by.
        var pinID: String? { item.raw["displayIdentifier"]?.string ?? item.raw["bundleIdentifier"]?.string }
    }

    public struct Page: Sendable, Hashable {
        /// In list order. A page with pins is kept in screen order, the order SpringBoard reads it back in.
        public var entries: [Entry] = []
        /// Entries placed at a fixed cell, leaving gaps around them: entry id → cell.
        public var pins: [Int: Cell] = [:]
    }

    public enum Container: Sendable, Hashable {
        case dock
        case page(Int)
        /// A folder by entry id, and one of its pages; nil for the first page with room.
        case folder(Int, page: Int?)
        case parked
        /// Apps to delete from the phone at Apply.
        case toDelete
    }

    public enum Target: Sendable, Hashable {
        /// In front of an entry, in whatever holds it. Beside an app set apart, the free cell
        /// on that side of it.
        case before(Int)
        case after(Int)
        case end(Container)
        /// A cell on a page. The items are pinned there, unless they'd land there anyway.
        case cell(page: Int, Cell)
        /// A new page, inserted at this index.
        case newPage(Int)
    }

    /// Where an entry is.
    public enum Spot: Sendable, Hashable {
        case dock(Int)
        case page(Int, index: Int)
        case folder(Int, page: Int, index: Int)
        case parked(Int)
        case toDelete(Int)
    }

    public private(set) var dock: [Entry]
    public internal(set) var pages: [Page]
    /// Items taken off the Home Screen to place later. At Apply, apps still here go to the
    /// App Library and anything else is deleted.
    public internal(set) var parked: [Entry] = []
    /// Apps to delete from the phone, with their data, at Apply. Only apps go here.
    public private(set) var toDelete: [Entry] = []
    public let metrics: HomeScreenMetrics
    private var nextID: Int

    /// `pins` holds, per page, the cell of each pinned item by its SpringBoard id. Pins that
    /// don't match the page are dropped. `parked` starts Parking with these items, and
    /// `toDelete` To Delete.
    public init(_ layout: Layout, pins: [[String: Int]] = [], parked: [Item] = [], toDelete: [Item] = [],
                metrics: HomeScreenMetrics = .phone) {
        self.metrics = metrics
        var next = 0
        func wrap(_ item: Item) -> Entry {
            next += 1
            if case .folder(let pages) = item.kind {
                let id = next
                return Entry(id: id, item: item, folderPages: pages.map { $0.map(wrap) })
            }
            return Entry(id: next, item: item, folderPages: nil)
        }
        dock = layout.dock.map(wrap)
        pages = layout.pages.map { Page(entries: $0.map(wrap)) }
        self.parked = parked.map(wrap)
        self.toDelete = toDelete.map(wrap)
        nextID = next
        for (index, pagePins) in pins.enumerated() where index < pages.count && !pagePins.isEmpty {
            var cells: [Int: Cell] = [:]
            for (key, number) in pagePins {
                guard let entry = pages[index].entries.first(where: { $0.isIcon && $0.pinID == key && cells[$0.id] == nil }),
                      number >= 0, number < metrics.columns * metrics.rows else { continue }
                cells[entry.id] = Cell(number: number, columns: metrics.columns)
            }
            pages[index].pins = cells
        }
        tidy()
    }

    // MARK: - reading

    public func entry(_ id: Int) -> Entry? {
        switch spot(of: id) {
        case .dock(let i): dock[i]
        case .page(let p, let i): pages[p].entries[i]
        case .folder(let folder, let page, let i): entry(folder)?.folderPages?[page][i]
        case .parked(let i): parked[i]
        case .toDelete(let i): toDelete[i]
        case nil: nil
        }
    }

    /// The cell of an entry on a page.
    public func cell(of id: Int) -> Cell? {
        guard case .page(let p, let i) = spot(of: id) else { return nil }
        let cells = cells(of: p)
        return cells.indices.contains(i) ? cells[i] : nil
    }

    public func spot(of id: Int) -> Spot? {
        func inFolders(_ entries: [Entry]) -> Spot? {
            for folder in entries {
                for (p, page) in (folder.folderPages ?? []).enumerated() {
                    if let i = page.firstIndex(where: { $0.id == id }) { return .folder(folder.id, page: p, index: i) }
                }
            }
            return nil
        }
        if let i = dock.firstIndex(where: { $0.id == id }) { return .dock(i) }
        for (p, page) in pages.enumerated() {
            if let i = page.entries.firstIndex(where: { $0.id == id }) { return .page(p, index: i) }
        }
        if let i = parked.firstIndex(where: { $0.id == id }) { return .parked(i) }
        if let i = toDelete.firstIndex(where: { $0.id == id }) { return .toDelete(i) }
        return inFolders(dock) ?? pages.lazy.compactMap { inFolders($0.entries) }.first ?? inFolders(parked)
    }

    /// A page, or an empty one if there's no such page: a view can still be drawing a page an
    /// edit just took away.
    public func page(_ index: Int) -> Page {
        pages.indices.contains(index) ? pages[index] : Page()
    }

    /// Cells of a page's entries, in entry order.
    public func cells(of page: Int) -> [Cell] {
        guard pages.indices.contains(page) else { return [] }
        let entries = pages[page].entries
        return arrange(spans(entries), pins: pinIndexes(pages[page]), columns: metrics.columns) ?? []
    }

    /// Bundle ids of the apps on the Home Screen, in Parking and in To Delete.
    public var appIDs: Set<String> {
        var ids = Set<String>()
        for entry in dock + pages.flatMap(\.entries) + parked + toDelete {
            if let id = entry.appID { ids.insert(id) }
            for inner in entry.contents { if let id = inner.appID { ids.insert(id) } }
        }
        return ids
    }

    /// The layout to write, and the pins of each of its pages (SpringBoard id → cell number).
    /// Empty pages are left out, as SpringBoard drops them, and so are Parking and To Delete.
    public var output: (layout: Layout, pins: [[String: Int]]) {
        let kept = pages.filter { !$0.entries.isEmpty }
        let layout = Layout(dock: dock.map(\.written), pages: kept.map { $0.entries.map(\.written) })
        let pins = kept.map { page in
            var out: [String: Int] = [:]
            for entry in page.entries {
                if let cell = page.pins[entry.id], let key = entry.pinID { out[key] = cell.number(columns: metrics.columns) }
            }
            return out
        }
        return (layout, pins)
    }

    // MARK: - editing

    /// Moves entries, in the order given, to a target. An entry inside a folder that is also
    /// moved stays in its folder.
    public mutating func move(_ ids: [Int], to target: Target) throws {
        switch target {
        case .before(let anchor), .after(let anchor): if ids == [anchor] { return }
        default: break
        }
        if isBesideToDelete(target), !ids.allSatisfy({ if case .toDelete? = spot(of: $0) { true } else { false } }) {
            throw Self.notToDelete
        }
        var failure: (any Error)?
        for candidate in candidates(for: target, moving: Set(ids), count: ids.count) {
            var copy = self
            let entries = copy.take(ids)
            guard !entries.isEmpty else { return }
            // A folder the move empties is gone before the items land, so it doesn't take up room.
            // Its emptied pages stay until after, so a folder page named by the target keeps its number.
            copy.dropEmptyFolders()
            do {
                try copy.put(entries, at: candidate)
            } catch {
                failure = error
                continue
            }
            copy.tidy()
            guard copy.landed(entries.map(\.id), at: candidate, beside: target) else { continue }
            self = copy
            return
        }
        if let failure { throw failure }
    }

    /// Adds new items, such as apps from the App Library. Returns their entry ids.
    @discardableResult
    public mutating func add(_ items: [Item], to target: Target) throws -> [Int] {
        guard !isBesideToDelete(target) else { throw Self.notToDelete }
        var failure: (any Error)?
        for candidate in candidates(for: target, moving: [], count: items.count) {
            var copy = self
            let entries = items.map { copy.wrapNew($0) }
            do {
                try copy.put(entries, at: candidate)
            } catch {
                failure = error
                continue
            }
            copy.tidy()
            guard copy.landed(entries.map(\.id), at: candidate, beside: target) else { continue }
            self = copy
            return entries.map(\.id)
        }
        throw failure ?? EditError("That spot changed during the drag. Drop it again.")
    }

    /// Apps get into To Delete only at its end, where the app's checks for deleting send them;
    /// a move beside one already there only reorders To Delete.
    private func isBesideToDelete(_ target: Target) -> Bool {
        switch target {
        case .before(let anchor), .after(let anchor):
            if case .toDelete? = spot(of: anchor) { return true }
            return false
        default:
            return false
        }
    }

    private static let notToDelete = EditError("Use Delete App to put apps in To Delete.")

    /// Takes entries off the Home Screen: apps go to the App Library at Apply, and anything
    /// else is deleted. Returns what was taken.
    @discardableResult
    public mutating func remove(_ ids: [Int]) -> [Entry] {
        let taken = take(ids)
        tidy()
        return taken
    }

    /// Puts apps and web clips in a new folder, in the place of the first of them, or of
    /// `anchor`, which then goes first: an app dropped on another makes a folder where that one was.
    @discardableResult
    public mutating func makeFolder(named name: String, from ids: [Int], at anchor: Int? = nil) throws -> Int {
        var copy = self
        let order = anchor.map { anchor in [anchor] + copy.ordered(ids).filter { $0 != anchor } } ?? copy.ordered(ids)
        guard let first = order.first, let spot = copy.spot(of: first) else { return 0 }
        guard order.allSatisfy({ copy.entry($0)?.isIcon == true }) else {
            throw EditError("Only apps and web clips go in folders.")
        }
        let target: Target
        switch spot {
        case .folder: throw EditError("Folders can't go in folders.")
        case .toDelete: throw EditError("Apps in To Delete can't go in a folder. Move them out first.")
        case .dock(let i): target = copy.dock[(i + 1)...].first { !order.contains($0.id) }.map { .before($0.id) } ?? .end(.dock)
        case .page(let p, let i):
            // Folders can't be pinned, so the folder goes in line.
            target = copy.pages[p].entries[(i + 1)...].first { !order.contains($0.id) }.map { .before($0.id) } ?? .end(.page(p))
        case .parked(let i): target = copy.parked[(i + 1)...].first { !order.contains($0.id) }.map { .before($0.id) } ?? .end(.parked)
        }
        let entries = copy.take(order)
        let size = metrics.folderPageSize
        let folderPages = stride(from: 0, to: entries.count, by: size).map { Array(entries[$0..<min($0 + size, entries.count)]) }
        guard folderPages.count <= metrics.folderMaxPages else { throw EditError("A folder holds \(metrics.folderPageSize * metrics.folderMaxPages) apps. Put the rest in a second folder.") }
        // listType, not iconType: SpringBoard drops folders written with iconType.
        var folder = copy.wrapNew(Item(raw: ["listType": .string("folder"), "displayName": .string(name), "iconLists": .array([])]))
        folder.folderPages = folderPages
        try copy.put([folder], at: target)
        copy.tidy()
        self = copy
        return folder.id
    }

    /// Swaps an entry's dictionary, as when an app's offloaded state changed since the read.
    public mutating func replaceItem(_ id: Int, with item: Item) {
        update(id) { entry in
            guard !entry.isFolder else { return }
            entry.item = item
        }
    }

    public mutating func rename(folder id: Int, to name: String) {
        update(id) { entry in
            guard entry.isFolder else { return }
            var raw = entry.item.raw
            raw["displayName"] = .string(name)
            entry.item = Item(raw: raw)
        }
    }

    /// Changes a widget's size where it is. The page must have room for it.
    public mutating func resize(widget id: Int, to size: String) throws {
        guard let entry = entry(id), let current = entry.resizableSize else { throw EditError("Only widgets have sizes.") }
        guard current != size else { return }
        var copy = self
        var raw = entry.item.raw
        raw["gridSize"] = .string(size)
        copy.replaceItem(id, with: Item(raw: raw))
        if case .page(let p, _)? = copy.spot(of: id), !copy.fits(p) {
            throw EditError("Page \(p + 1) has no room for a \(size) widget. Move something off it first.")
        }
        copy.tidy()
        self = copy
    }

    /// Takes a folder apart: its contents go where it was, as far as there's room, and the rest
    /// to Parking. Returns how many were parked.
    @discardableResult
    public mutating func dissolve(folder id: Int) -> Int {
        guard let folder = entry(id), folder.isFolder, let spot = spot(of: id) else { return 0 }
        let contents = folder.contents
        let target: Target = switch spot {
        case .dock(let i): dock.indices.contains(i + 1) ? .before(dock[i + 1].id) : .end(.dock)
        case .page(let p, let i):
            pages[p].entries.indices.contains(i + 1) ? .before(pages[p].entries[i + 1].id) : .end(.page(p))
        case .parked(let i): parked.indices.contains(i + 1) ? .before(parked[i + 1].id) : .end(.parked)
        case .folder, .toDelete: .end(.parked)
        }
        var copy = self
        _ = copy.take([id])
        var parkedCount = 0
        // Put in as many as fit, in order.
        for entry in contents {
            var attempt = copy
            if (try? attempt.put([entry], at: target)) != nil {
                copy = attempt
            } else {
                copy.parked.append(entry)
                parkedCount += 1
            }
        }
        copy.tidy()
        self = copy
        return parkedCount
    }

    /// Inserts an empty page.
    public mutating func addPage(at index: Int) throws {
        guard pages.count < metrics.maxPages else { throw EditError("The Home Screen holds \(metrics.maxPages) pages.") }
        pages.insert(Page(), at: min(max(0, index), pages.count))
    }

    /// Deletes a page. Its items go to Parking.
    public mutating func removePage(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        parked += pages.remove(at: index).entries
        tidy()
    }

    public mutating func movePage(_ from: Int, to: Int) {
        guard pages.indices.contains(from), from != to else { return }
        let page = pages.remove(at: from)
        pages.insert(page, at: min(max(0, to), pages.count))
    }

    /// Sorts a page, the dock, Parking or a folder. On a page, widgets and pinned items stay
    /// where they are and the rest are sorted around them.
    public mutating func sort(_ container: Container, by areInIncreasingOrder: (Entry, Entry) -> Bool) {
        func sorted(_ entries: [Entry], keeping fixed: (Entry) -> Bool) -> [Entry] {
            let movable = entries.filter { !fixed($0) }.sorted(by: areInIncreasingOrder)
            var iterator = movable.makeIterator()
            return entries.map { fixed($0) ? $0 : iterator.next()! }
        }
        switch container {
        case .dock: dock = sorted(dock) { _ in false }
        case .parked: parked = sorted(parked) { _ in false }
        case .toDelete: toDelete = sorted(toDelete) { _ in false }
        case .page(let p):
            guard pages.indices.contains(p) else { return }
            let pins = pages[p].pins
            pages[p].entries = sorted(pages[p].entries) { $0.isWidget || pins[$0.id] != nil }
        case .folder(let id, _):
            guard let folder = entry(id), folder.isFolder else { return }
            let size = metrics.folderPageSize
            let all = folder.contents.sorted(by: areInIncreasingOrder)
            update(id) { $0.folderPages = stride(from: 0, to: all.count, by: size).map { Array(all[$0..<min($0 + size, all.count)]) } }
        }
        tidy()
    }

    /// Puts a pinned item back in line.
    public mutating func unpin(_ id: Int) {
        for p in pages.indices where pages[p].pins[id] != nil {
            pages[p].pins[id] = nil
        }
        tidy()
    }

    // MARK: - arranging every page

    /// Puts every page's items one after another from the first page, as many to a page as
    /// fit, in the order they're in now. Gaps close and empty pages go. Returns how many items
    /// went to Parking because the Home Screen ran out of pages.
    @discardableResult
    public mutating func fillFromStart() -> Int {
        flow(pages.flatMap(\.entries))
    }

    /// Puts every page's items in one sorted run from the first page. Widgets stay on their
    /// page, first, and the sorted items fill in after them. Returns how many items went to
    /// Parking because the Home Screen ran out of pages.
    @discardableResult
    public mutating func sortAcrossPages(by areInIncreasingOrder: (Entry, Entry) -> Bool) -> Int {
        let widgets = pages.map { $0.entries.filter(\.isWidget) }
        return flow(pages.flatMap { $0.entries.filter { !$0.isWidget } }.sorted(by: areInIncreasingOrder), first: widgets)
    }

    /// Takes these folders apart where they are on their pages: their apps take the folder's
    /// place, in order. What no longer fits on the page goes onto a new page after it.
    /// Folders in the dock or Parking stay. Returns how many items went to Parking because
    /// the Home Screen ran out of pages.
    @discardableResult
    public mutating func takeAppsOutOfFolders(_ ids: Set<Int>) -> Int {
        let parkedBefore = parked.count
        var p = 0
        while p < pages.count {
            guard pages[p].entries.contains(where: { $0.isFolder && ids.contains($0.id) }) else {
                p += 1
                continue
            }
            expandFolders(ids, on: p)
            let overflow = takeOverflow(from: p)
            p = addPages(for: overflow, after: p) + 1
        }
        tidy()
        return parked.count - parkedBefore
    }

    /// Deletes the pages with nothing on them. One page stays, since the dock shows on it.
    public mutating func removeEmptyPages() {
        pages.removeAll { $0.entries.isEmpty }
        if pages.isEmpty { pages = [Page()] }
    }

    // MARK: - internals

    /// Puts the contents of these folders in their place on a page, whether or not they fit.
    private mutating func expandFolders(_ ids: Set<Int>, on p: Int) {
        // SpringBoard takes pins by app id, so a copy of an app set apart on this page can't
        // come out beside it.
        let pinned = Set(pages[p].entries.filter { pages[p].pins[$0.id] != nil }.compactMap(\.pinID))
        var expanded: [Entry] = []
        for entry in pages[p].entries {
            guard entry.isFolder, ids.contains(entry.id) else {
                expanded.append(entry)
                continue
            }
            for app in entry.contents {
                if let key = app.pinID, pinned.contains(key) { parked.append(app) } else { expanded.append(app) }
            }
        }
        pages[p].entries = expanded
    }

    /// Takes entries off the end of a page until the rest fit, and returns them in order.
    private mutating func takeOverflow(from p: Int) -> [Entry] {
        var overflow: [Entry] = []
        while !fits(p), let last = pages[p].entries.popLast() {
            pages[p].pins[last.id] = nil
            overflow.insert(last, at: 0)
        }
        return overflow
    }

    /// Puts entries on new pages right after page `p`, so the pages after keep their items. What
    /// there are no pages for goes to Parking. Returns the last page added, or `p`.
    private mutating func addPages(for entries: [Entry], after p: Int) -> Int {
        var p = p
        var overflow = entries
        while !overflow.isEmpty {
            guard pages.count < metrics.maxPages else {
                parked += overflow
                break
            }
            p += 1
            pages.insert(Page(), at: p)
            while let next = overflow.first {
                pages[p].entries.append(next)
                guard fits(p) else {
                    pages[p].entries.removeLast()
                    break
                }
                overflow.removeFirst()
            }
            // Too big for an empty page: nothing will take it.
            if pages[p].entries.isEmpty { parked.append(overflow.removeFirst()) }
        }
        return p
    }

    /// Replaces the pages with `entries` laid out in order from the first page, each page as
    /// full as it goes. `first` holds, by page, entries that go at the start of that page.
    /// What doesn't fit on the last page the Home Screen holds goes to Parking; returns how many.
    @discardableResult
    private mutating func flow(_ entries: [Entry], first: [[Entry]] = []) -> Int {
        let parkedBefore = parked.count
        var queue = entries[...]
        var out: [Page] = []
        while !queue.isEmpty || first.dropFirst(out.count).contains(where: { !$0.isEmpty }) {
            guard out.count < metrics.maxPages else {
                parked += first.dropFirst(out.count).joined()
                parked += queue
                break
            }
            var page = Page(entries: first.indices.contains(out.count) ? first[out.count] : [])
            while let next = queue.first {
                page.entries.append(next)
                guard arrange(spans(page.entries), pins: [:], columns: metrics.columns, rows: metrics.rows) != nil else {
                    page.entries.removeLast()
                    break
                }
                queue.removeFirst()
            }
            // Too big for an empty page: nothing will take it.
            if page.entries.isEmpty, let next = queue.popFirst() { parked.append(next) }
            out.append(page)
        }
        pages = out
        removeEmptyPages()
        tidy()
        return parked.count - parkedBefore
    }

    /// Where a drop of `count` entries at `target` can go, best first. Beside an app set apart,
    /// that's the cells on that side of it, or its own cell when it moves too. After an entry, or
    /// in front of one that won't be there, is in front of the next entry that stays, or at the end.
    private func candidates(for target: Target, moving: Set<Int>, count: Int) -> [Target] {
        guard let (anchor, after) = target.anchor else { return [target] }
        guard let spot = spot(of: anchor), let anchorEntry = entry(anchor) else { return [target] }
        // A moving entry, or a folder the move empties, won't be there to drop beside.
        func leaves(_ entry: Entry) -> Bool {
            moving.contains(entry.id) || (entry.isFolder && entry.contents.allSatisfy { moving.contains($0.id) })
        }
        var out: [Target] = []
        if case .page(let p, _) = spot, let cell = pages[p].pins[anchor] {
            let number = cell.number(columns: metrics.columns) + (moving.contains(anchor) ? 0 : after ? 1 : -count)
            if (0..<metrics.columns * metrics.rows).contains(number) {
                out.append(.cell(page: p, Cell(number: number, columns: metrics.columns)))
            }
        }
        guard after || leaves(anchorEntry) else { return out + [target] }
        if let inLine = inLine(after: spot, leaves: leaves) { out.append(inLine) }
        return out
    }

    /// In front of the next entry after `spot` that stays, or at the end of what holds it. Nil in
    /// a folder that leaves too.
    private func inLine(after spot: Spot, leaves: (Entry) -> Bool) -> Target? {
        func next(_ entries: [Entry], _ i: Int, or container: Container) -> Target {
            entries[(i + 1)...].first { !leaves($0) }.map { .before($0.id) } ?? .end(container)
        }
        switch spot {
        case .dock(let i): return next(dock, i, or: .dock)
        case .page(let p, let i): return next(pages[p].entries, i, or: .page(p))
        case .folder(let folder, let fp, let i):
            // A folder the move empties is gone, and with it the place to drop.
            guard let entry = entry(folder), !leaves(entry), let folderPages = entry.folderPages else { return nil }
            return next(folderPages[fp], i, or: .folder(folder, page: fp))
        case .parked(let i): return next(parked, i, or: .parked)
        case .toDelete(let i): return next(toDelete, i, or: .toDelete)
        }
    }

    /// Whether entries put on a cell beside an app set apart all landed on that side of it.
    private func landed(_ ids: [Int], at candidate: Target, beside target: Target) -> Bool {
        guard case .cell(_, let start) = candidate, let (anchor, after) = target.anchor else { return true }
        let numbers = ids.map { cell(of: $0)?.number(columns: metrics.columns) }
        // It moved with them, so they all go from its cell.
        if ids.contains(anchor) {
            let first = start.number(columns: metrics.columns)
            return numbers.allSatisfy { $0.map { $0 >= first } ?? false }
        }
        guard let side = cell(of: anchor)?.number(columns: metrics.columns) else { return true }
        return numbers.allSatisfy { $0.map { after ? $0 > side : $0 < side } ?? false }
    }

    private mutating func wrapNew(_ item: Item) -> Entry {
        nextID += 1
        return Entry(id: nextID, item: item, folderPages: item.isFolderItem ? [] : nil)
    }

    /// The ids in Home Screen order: dock, pages, Parking, To Delete, each folder's contents after it.
    private func ordered(_ ids: [Int]) -> [Int] {
        let wanted = Set(ids)
        var out: [Int] = []
        for entry in dock + pages.flatMap(\.entries) + parked + toDelete {
            if wanted.contains(entry.id) { out.append(entry.id) }
            out += entry.contents.map(\.id).filter(wanted.contains)
        }
        return out
    }

    private mutating func update(_ id: Int, _ change: (inout Entry) -> Void) {
        func apply(_ entries: inout [Entry]) -> Bool {
            for i in entries.indices {
                if entries[i].id == id {
                    change(&entries[i])
                    return true
                }
                if entries[i].folderPages != nil {
                    for p in entries[i].folderPages!.indices where apply(&entries[i].folderPages![p]) { return true }
                }
            }
            return false
        }
        if apply(&dock) || apply(&parked) || apply(&toDelete) { return }
        for p in pages.indices where apply(&pages[p].entries) { return }
    }

    /// Removes entries from wherever they are and returns them in the order given. An entry
    /// inside a folder that is also taken stays in it.
    mutating func take(_ ids: [Int]) -> [Entry] {
        var taken: [Int: Entry] = [:]
        let wanted = Set(ids)
        func pull(_ entries: inout [Entry]) {
            entries.removeAll { entry in
                guard wanted.contains(entry.id) else { return false }
                taken[entry.id] = entry
                return true
            }
            for i in entries.indices where entries[i].folderPages != nil {
                for p in entries[i].folderPages!.indices { pull(&entries[i].folderPages![p]) }
            }
        }
        pull(&dock)
        pull(&parked)
        pull(&toDelete)
        for p in pages.indices {
            pull(&pages[p].entries)
            for id in wanted { pages[p].pins[id] = nil }
        }
        return ids.compactMap { taken.removeValue(forKey: $0) }
    }

    private mutating func put(_ entries: [Entry], at target: Target) throws {
        guard !entries.isEmpty else { return }
        switch target {
        case .before(let anchor):
            switch spot(of: anchor) {
            case .dock(let i): try insert(entries, into: .dock, at: i)
            case .page(let p, let i): try insert(entries, into: .page(p), at: i)
            case .folder(let folder, let page, let i): try insert(entries, into: .folder(folder, page: page), at: i)
            case .parked(let i): try insert(entries, into: .parked, at: i)
            case .toDelete(let i): try insert(entries, into: .toDelete, at: i)
            case nil: throw EditError("That spot changed during the drag. Drop it again.")
            }
        case .after:
            throw EditError("That spot changed during the drag. Drop it again.")
        case .end(let container):
            try insert(entries, into: container, at: nil)
        case .newPage(let index):
            try addPage(at: index)
            try insert(entries, into: .page(min(max(0, index), pages.count - 1)), at: nil)
        case .cell(let p, let cell):
            try insert(entries, onto: cell, of: p)
        }
    }

    /// Puts entries on a cell of a page and the free ones after it. They're pinned there, unless
    /// they'd land there in line.
    private mutating func insert(_ entries: [Entry], onto cell: Cell, of p: Int) throws {
        guard pages.indices.contains(p) else { throw EditError("That page changed during the drag. Drop it again.") }
        // Appended in line, would the first one land on this cell? Then no pin is needed.
        var inLine = self
        let appended = (try? inLine.insert(entries, into: .page(p), at: nil)) != nil
        if appended, let index = inLine.pages[p].entries.firstIndex(where: { $0.id == entries.first?.id }),
           inLine.cells(of: p)[index] == cell {
            self = inLine
            return
        }
        // How an iPad takes pins, with a grid that turns with it, isn't known.
        guard !metrics.isPad else {
            throw EditError(appended ? "Sator can't leave gaps on an iPad yet. Drop it next to an item, or on the next free spot."
                                     : "Page \(p + 1) is full. Drop it on another page, or on New Page.")
        }
        // Only apps and web clips can be pinned.
        guard entries.allSatisfy(\.isIcon) else {
            throw EditError(appended ? "Folders and widgets can't sit apart. Drop it next to an item, or on the next free spot."
                                     : "Page \(p + 1) is full. Drop it on another page, or on New Page.")
        }
        try pin(entries, from: cell, of: p)
    }

    /// Pins each entry to the next free cell from here, row by row.
    private mutating func pin(_ entries: [Entry], from cell: Cell, of p: Int) throws {
        let columns = metrics.columns
        let occupied = occupiedCells(of: p)
        // The first goes exactly where it was dropped, the rest to the next free cells.
        guard !occupied.contains(cell) else {
            throw EditError("That spot fills up once the item moves. Drop it on another one.")
        }
        var number = cell.number(columns: columns)
        for entry in entries {
            while number < columns * metrics.rows, occupied.contains(Cell(number: number, columns: columns)) { number += 1 }
            guard number < columns * metrics.rows else { throw EditError("Page \(p + 1) is full. Drop it on another page, or on New Page.") }
            pages[p].entries.append(entry)
            pages[p].pins[entry.id] = Cell(number: number, columns: columns)
            number += 1
        }
        guard fits(p) else { throw EditError("Page \(p + 1) is full. Drop it on another page, or on New Page.") }
        try checkPinIDs(p)
    }

    private func occupiedCells(of p: Int) -> Set<Cell> {
        Set(zip(pages[p].entries, cells(of: p)).flatMap { entry, cell in
            let span = entry.item.span(on: metrics)
            return (0..<span.rows).flatMap { r in (0..<span.columns).map { Cell(column: cell.column + $0, row: cell.row + r) } }
        })
    }

    private mutating func insert(_ entries: [Entry], into container: Container, at index: Int?) throws {
        switch container {
        case .dock:
            guard !entries.contains(where: \.isWidget) else { throw EditError("Widgets can't go in the dock.") }
            guard dock.count + entries.count <= metrics.dockCount else {
                throw EditError("The dock holds \(metrics.dockCount) items. Move one out first.")
            }
            dock.insert(contentsOf: entries, at: min(index ?? dock.count, dock.count))
        case .page(let p):
            guard pages.indices.contains(p) else { throw EditError("That page changed during the drag. Drop it again.") }
            pages[p].entries.insert(contentsOf: entries, at: min(index ?? pages[p].entries.count, pages[p].entries.count))
            guard fits(p) else { throw EditError("Page \(p + 1) is full. Drop it on another page, or on New Page.") }
            try checkPinIDs(p)
        case .parked:
            parked.insert(contentsOf: entries, at: min(index ?? parked.count, parked.count))
        case .toDelete:
            // A folder's apps go, and the folder with them.
            let apps = entries.flatMap { $0.isFolder ? $0.contents : [$0] }
            guard apps.allSatisfy({ $0.appID != nil }) else {
                throw EditError("Only apps go to To Delete. Delete widgets and web clips from their menu.")
            }
            guard apps.allSatisfy(\.isDeletable) else {
                throw EditError("Safari web apps can't go to To Delete. Delete them on the device.")
            }
            toDelete.insert(contentsOf: apps, at: min(index ?? toDelete.count, toDelete.count))
        case .folder(let id, let page):
            try insert(entries, intoFolder: id, page: page, at: index)
        }
    }

    private mutating func insert(_ entries: [Entry], intoFolder id: Int, page: Int?, at index: Int?) throws {
        guard entries.allSatisfy(\.isIcon) else {
            throw EditError(entries.contains(where: \.isFolder) ? "Folders can't go in folders." : "Only apps and web clips go in folders.")
        }
        guard entry(id)?.isFolder == true else { throw EditError("That folder changed during the drag. Drop it again.") }
        var failure: EditError?
        let size = metrics.folderPageSize
        let maxPages = metrics.folderMaxPages
        update(id) { folder in
            guard var folderPages = folder.folderPages else { return }
            if folderPages.isEmpty { folderPages = [[]] }
            var p = page ?? folderPages.firstIndex { $0.count < size } ?? folderPages.count
            if p >= folderPages.count {
                folderPages.append([])
                p = folderPages.count - 1
            }
            folderPages[p].insert(contentsOf: entries, at: min(index ?? folderPages[p].count, folderPages[p].count))
            // A full page pushes its last items onto the next one.
            var i = p
            while i < folderPages.count, folderPages[i].count > size {
                let overflow = Array(folderPages[i][size...])
                folderPages[i].removeLast(overflow.count)
                if i + 1 == folderPages.count { folderPages.append([]) }
                folderPages[i + 1].insert(contentsOf: overflow, at: 0)
                i += 1
            }
            guard folderPages.count <= maxPages else {
                failure = EditError("The folder is full: it holds \(size * maxPages) apps. Put it in a second folder.")
                return
            }
            folder.folderPages = folderPages
        }
        if let failure { throw failure }
    }

    func spans(_ entries: [Entry]) -> [Span] {
        entries.map { $0.item.span(on: metrics) }
    }

    private func pinIndexes(_ page: Page) -> [Int: Cell] {
        var out: [Int: Cell] = [:]
        for (index, entry) in page.entries.enumerated() {
            if let cell = page.pins[entry.id] { out[index] = cell }
        }
        return out
    }

    /// SpringBoard takes pins by app id, so a pinned app can't have a second copy on its page.
    private func checkPinIDs(_ p: Int) throws {
        let page = pages[p]
        for entry in page.entries where page.pins[entry.id] != nil {
            if page.entries.count(where: { $0.pinID == entry.pinID }) > 1 {
                throw EditError("An app set apart can't have a second copy on its page.")
            }
        }
    }

    private func fits(_ p: Int) -> Bool {
        arrange(spans(pages[p].entries), pins: pinIndexes(pages[p]), columns: metrics.columns, rows: metrics.rows) != nil
    }

    /// Removes folders with nothing left in them.
    private mutating func dropEmptyFolders() {
        func isEmptyFolder(_ entry: Entry) -> Bool { entry.isFolder && entry.contents.isEmpty }
        dock.removeAll(where: isEmptyFolder)
        parked.removeAll(where: isEmptyFolder)
        for p in pages.indices { pages[p].entries.removeAll(where: isEmptyFolder) }
    }

    /// Drops empty folder pages and empty folders, as the phone does, and pins of items that
    /// left their page or can't be pinned; puts pages with pins in screen order.
    mutating func tidy() {
        func clean(_ entries: [Entry]) -> [Entry] {
            entries.compactMap { entry in
                guard var folderPages = entry.folderPages else { return entry }
                folderPages.removeAll(where: \.isEmpty)
                guard !folderPages.isEmpty else { return nil }
                var copy = entry
                copy.folderPages = folderPages
                return copy
            }
        }
        dock = clean(dock)
        parked = clean(parked)
        for p in pages.indices {
            pages[p].entries = clean(pages[p].entries)
            let pinnable = Set(pages[p].entries.filter(\.isIcon).map(\.id))
            pages[p].pins = pages[p].pins.filter { pinnable.contains($0.key) }
            guard !pages[p].pins.isEmpty else { continue }
            guard let cells = arrange(spans(pages[p].entries), pins: pinIndexes(pages[p]), columns: metrics.columns) else {
                pages[p].pins = [:]
                continue
            }
            let order = zip(pages[p].entries, cells).sorted {
                $0.1.number(columns: metrics.columns) < $1.1.number(columns: metrics.columns)
            }
            pages[p].entries = order.map(\.0)
        }
    }
}

extension EditableLayout.Target {
    /// The entry this is beside, and whether it's after it; nil for the others.
    fileprivate var anchor: (id: Int, after: Bool)? {
        switch self {
        case .before(let id): (id, false)
        case .after(let id): (id, true)
        case .end, .cell, .newPage: nil
        }
    }
}

public struct EditError: Error, CustomStringConvertible, Sendable, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

extension Item {
    var isFolderItem: Bool {
        if case .folder = kind { true } else { false }
    }

    /// The dictionary SpringBoard takes for an app placed from the App Library. An offloaded
    /// app has no bundleIdentifier, as SpringBoard writes it.
    public static func app(_ bundleID: String, offloaded: Bool) -> Item {
        offloaded
            ? Item(raw: ["displayIdentifier": .string(bundleID)])
            : Item(raw: ["bundleIdentifier": .string(bundleID), "displayIdentifier": .string(bundleID)])
    }
}
