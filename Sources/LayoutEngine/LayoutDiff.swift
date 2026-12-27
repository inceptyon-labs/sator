import Foundation

extension Item {
    /// Follows an item from one read to the next: the bundle id for apps, a widget's or web
    /// clip's own id, and the name for folders, which have no id.
    public var identity: String {
        switch kind {
        case .app(let id), .offloadedApp(let id): "app:\(id)"
        case .webClip(let url): "webclip:\(instanceID ?? url)"
        case .widget(let id, _): "widget:\(instanceID ?? id)"
        case .folder: "folder:\(displayName ?? "")"
        case .unknown: "other:\(signature)"
        }
    }
}

extension Layout {
    /// App names by bundle id, from the apps on the dock, pages and in folders.
    public var appNames: [String: String] {
        var names: [String: String] = [:]
        func walk(_ items: [Item]) {
            for item in items {
                switch item.kind {
                // A copy of an app has no name.
                case .app(let id), .offloadedApp(let id): if let name = item.displayName { names[id] = name }
                case .folder(let pages): pages.forEach(walk)
                default: break
                }
            }
        }
        walk(dock)
        pages.forEach(walk)
        return names
    }

    /// The name shown for an item. Widgets have none of their own, so they take their app's.
    public func title(of item: Item, appNames: [String: String]) -> String {
        if let name = item.displayName { return name }
        if case .app(let id) = item.kind, let name = appNames[id] { return name }
        if case .offloadedApp(let id) = item.kind, let name = appNames[id] { return name }
        if case .widget(let id, _) = item.kind { return widgetTitle(of: item, id: id, appNames: appNames) }
        return item.identity
    }

    /// The widget's own name, the same wherever it's shown: "com.apple.CalendarWidget.CalendarUpNextWidget"
    /// → "Calendar Up Next". The app's name when the widget's says nothing.
    private func widgetTitle(of item: Item, id: String, appNames: [String: String]) -> String {
        let widget = item.shownWidget
        let id = item.raw["elements"] == nil ? id : widget["widgetIdentifier"]?.string ?? id
        let app = item.widgetAppID.flatMap { appNames[$0] }
        let own = id.split(separator: ".").last ?? Substring(id)
        // A stack's widgets can have ids that aren't names, such as "com.apple.mobiletimer.datetime".
        if item.raw["elements"] != nil, own.first?.isLowercase == true, let app { return app }
        let words = Self.words(inWidgetName: own)
        if !words.isEmpty, words.lowercased() != "widget" { return words }
        if let app { return app }
        return words.isEmpty ? item.identity : words
    }

    /// "CalendarUpNextWidget" → "Calendar Up Next".
    private static func words(inWidgetName name: Substring) -> String {
        var words = ""
        for character in name {
            if character.isUppercase, let last = words.last, last.isLowercase { words.append(" ") }
            words.append(character)
        }
        if words.hasSuffix(" Widget") { words = String(words.dropLast(7)) }
        return words
    }
}

/// Where an item is: the dock or a page (numbered from 0), and the folder it's in, if any.
public struct Place: Sendable, Hashable {
    public enum List: Sendable, Hashable, Comparable {
        case dock
        case page(Int)
    }

    public var list: List
    public var folder: String?

    public init(_ list: List, folder: String? = nil) {
        self.list = list
        self.folder = folder
    }
}

/// What changed between two reads of one device's Home Screen.
///
/// Pages are matched by the items they share, wherever they are now, so removing or moving
/// a page doesn't count the items on other pages as moved.
public struct LayoutDiff: Sendable, Hashable {
    public struct Change: Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            case added
            case removed
            /// From its place in the old layout, in the old layout's page numbers.
            case moved(from: Place)
            /// A widget that changed size. One that also moved has both changes.
            case resized(from: String?, to: String?)
            /// A folder with a new name; told apart from a new folder by its contents.
            case renamed(from: String)
        }

        public let kind: Kind
        public let name: String
        /// The item's `identity`.
        public let identity: String
        /// Its place in the new layout; for a removed item, its place in the old one.
        public let place: Place
    }

    public private(set) var changes: [Change] = []
    /// Lists and folders (new page numbers) whose remaining items are in a different order,
    /// or split across folder pages differently.
    public private(set) var reordered: [Place] = []
    /// For each reordered place, the names of the fewest items whose moves give the new order,
    /// in their new order. Empty when only the split across a folder's pages changed.
    public private(set) var reorderedNames: [Place: [String]] = [:]
    /// For each new page, the old page it continues, or nil for a new page.
    public private(set) var pageOrigins: [Int?] = []
    /// Old pages that no new page continues.
    public private(set) var removedPages: [Int] = []
    /// New pages that moved relative to the others, beyond the shift from added and removed pages.
    public private(set) var movedPages: [Int] = []

    /// The new page that continues an old one.
    public func newPage(continuing old: Int) -> Int? {
        pageOrigins.firstIndex(of: old)
    }

    public var isEmpty: Bool {
        changes.isEmpty && reordered.isEmpty && removedPages.isEmpty
            && pageOrigins.enumerated().allSatisfy { $0.element == $0.offset }
    }

    /// `appNames`: names for apps whose items carry none, such as ones added from the App Library.
    public init(from old: Layout, to new: Layout, appNames: [String: String] = [:]) {
        let renames = Self.folderRenames(old: old, new: new)
        let before = Contents(old, appNames: appNames)
        let after = Contents(new, renamed: renames, appNames: appNames)
        let origins = Self.matchPages(old: before.pageItems, new: after.pageItems)
        pageOrigins = origins
        let continued = Set(origins.compactMap { $0 })
        removedPages = old.pages.indices.filter { !continued.contains($0) }
        movedPages = origins.indices.filter { page in
            guard let origin = origins[page] else { return false }
            let addedBefore = origins[..<page].count { $0 == nil }
            let removedBefore = removedPages.count { $0 < origin }
            return origin - removedBefore != page - addedBefore
        }
        let counterpart = counterparts(before, after)
        compareEntries(before, after, counterpart)
        compareOrder(before, after, counterpart)
    }

    /// Whether an item is in the same folder, or on the page that continues its old one, or still in the dock.
    private func stayed(_ was: Contents.Entry, _ now: Contents.Entry) -> Bool {
        if was.folder != nil || now.folder != nil { return was.folder == now.folder }
        switch (was.place.list, now.place.list) {
        case (.dock, .dock): return true
        case (.page(let i), .page(let j)): return pageOrigins[j] == i
        default: return false
        }
    }

    /// Pairs each new item with its old self: new identity → old identity. An item on the Home
    /// Screen more than once pairs with a copy in the same place first, then with the remaining
    /// copies in order.
    private func counterparts(_ before: Contents, _ after: Contents) -> [String: String] {
        var counterpart: [String: String] = [:]
        let oldCopies = Dictionary(grouping: before.entries, by: \.base)
        for (base, copies) in Dictionary(grouping: after.entries, by: \.base) {
            var candidates = oldCopies[base] ?? []
            var unpaired: [Contents.Entry] = []
            for copy in copies {
                if let index = candidates.firstIndex(where: { stayed($0, copy) }) {
                    counterpart[copy.identity] = candidates.remove(at: index).identity
                } else {
                    unpaired.append(copy)
                }
            }
            for (copy, candidate) in zip(unpaired, candidates) {
                counterpart[copy.identity] = candidate.identity
            }
        }
        return counterpart
    }

    /// Fills `changes`.
    private mutating func compareEntries(_ before: Contents, _ after: Contents, _ counterpart: [String: String]) {
        for entry in after.entries {
            guard let was = counterpart[entry.identity].flatMap({ before.byIdentity[$0] }) else {
                changes.append(Change(kind: .added, name: entry.name, identity: entry.base, place: entry.place))
                continue
            }
            if let oldName = entry.renamedFrom {
                changes.append(Change(kind: .renamed(from: oldName), name: entry.name, identity: entry.base, place: entry.place))
            }
            if !stayed(was, entry) {
                changes.append(Change(kind: .moved(from: was.place), name: entry.name, identity: entry.base, place: entry.place))
            }
            if was.size != entry.size {
                changes.append(Change(kind: .resized(from: was.size, to: entry.size), name: entry.name, identity: entry.base, place: entry.place))
            }
        }
        let paired = Set(counterpart.values)
        for entry in before.entries where !paired.contains(entry.identity) {
            changes.append(Change(kind: .removed, name: entry.name, identity: entry.base, place: entry.place))
        }
    }

    /// Fills `reordered` and `reorderedNames`.
    private mutating func compareOrder(_ before: Contents, _ after: Contents, _ counterpart: [String: String]) {
        for (container, ids) in after.containers {
            let oldContainer: Contents.Container? = switch container {
            case .dock: .dock
            case .page(let page): pageOrigins[page].map(Contents.Container.page)
            case .folder(let id): counterpart[id].map(Contents.Container.folder)
            }
            guard let oldContainer, let oldIDs = before.containers.first(where: { $0.key == oldContainer })?.ids else {
                continue
            }
            let mapped = ids.map { $0 == Contents.pageBreak ? $0 : counterpart[$0] ?? "" }
            let kept = Set(oldIDs).intersection(mapped)
            let oldOrder = Contents.order(oldIDs, keeping: kept)
            let newOrder = Contents.order(mapped, keeping: kept)
            if newOrder != oldOrder {
                let place = after.place(of: container)
                reordered.append(place)
                let items = newOrder.filter { $0 != Contents.pageBreak }
                let rank = Dictionary(oldOrder.filter { $0 != Contents.pageBreak }.enumerated().map { ($1, $0) }) { a, _ in a }
                let stayed = Self.longestRising(items.map { rank[$0] ?? 0 })
                reorderedNames[place] = items.indices.filter { !stayed.contains($0) }.compactMap { before.byIdentity[items[$0]]?.name }
            }
        }
    }

    /// The indices of a longest rising run through `values`, not necessarily adjacent: the items
    /// that kept their order. The first longest one wins a tie.
    static func longestRising(_ values: [Int]) -> Set<Int> {
        var length = Array(repeating: 1, count: values.count)
        var previous = Array(repeating: -1, count: values.count)
        for i in values.indices {
            for j in 0..<i where values[j] < values[i] && length[j] + 1 > length[i] {
                length[i] = length[j] + 1
                previous[i] = j
            }
        }
        guard let longest = length.max(), var i = length.firstIndex(of: longest) else { return [] }
        var out: Set<Int> = []
        while i >= 0 {
            out.insert(i)
            i = previous[i]
        }
        return out
    }

    /// Folders whose name is new, paired with an old name that's gone by the apps they share,
    /// most shared first: new name → old name.
    static func folderRenames(old: Layout, new: Layout) -> [String: String] {
        func folders(_ layout: Layout) -> [String: Set<String>] {
            var out: [String: Set<String>] = [:]
            for item in layout.dock + layout.pages.flatMap({ $0 }) {
                if case .folder(let pages) = item.kind {
                    out[item.displayName ?? "", default: []].formUnion(pages.flatMap { $0 }.map(\.identity))
                }
            }
            return out
        }
        let before = folders(old)
        let after = folders(new)
        let gone = before.filter { after[$0.key] == nil }
        var candidates: [(new: String, old: String, shared: Int)] = []
        for (name, items) in after where before[name] == nil {
            for (oldName, oldItems) in gone {
                let shared = items.intersection(oldItems).count
                if shared > 0 { candidates.append((name, oldName, shared)) }
            }
        }
        candidates.sort { ($0.shared, $1.new, $1.old) > ($1.shared, $0.new, $0.old) }
        var renames: [String: String] = [:]
        var used = Set<String>()
        for candidate in candidates where renames[candidate.new] == nil && !used.contains(candidate.old) {
            renames[candidate.new] = candidate.old
            used.insert(candidate.old)
        }
        return renames
    }

    /// Pairs new pages with old ones by the items they share, largest overlaps first, so a
    /// page that moved is still found. Returns, for each new page, the old page it continues.
    static func matchPages(old: [Set<String>], new: [Set<String>]) -> [Int?] {
        var candidates: [(old: Int, new: Int, shared: Int)] = []
        for (i, oldPage) in old.enumerated() {
            for (j, newPage) in new.enumerated() {
                let shared = oldPage.intersection(newPage).count
                if shared > 0 { candidates.append((i, j, shared)) }
            }
        }
        candidates.sort {
            ($0.shared, -abs($0.old - $0.new), -$0.new) > ($1.shared, -abs($1.old - $1.new), -$1.new)
        }
        var origins = [Int?](repeating: nil, count: new.count)
        var used = Set<Int>()
        for candidate in candidates where origins[candidate.new] == nil && !used.contains(candidate.old) {
            origins[candidate.new] = candidate.old
            used.insert(candidate.old)
        }
        return origins
    }
}

/// Every item of a layout with its place, keyed by an identity made unique per layout.
private struct Contents {
    enum Container: Hashable {
        case dock
        case page(Int)
        case folder(String)
    }

    struct Entry {
        /// `Item.identity`, with "#2", "#3"… for further copies.
        let identity: String
        let base: String
        let name: String
        let place: Place
        /// The identity of the folder the item is in.
        let folder: String?
        /// A widget's size.
        let size: String?
        /// A renamed folder's old name.
        var renamedFrom: String?
    }

    /// Separates the pages of a folder in its item order.
    static let pageBreak = "\u{1F}"

    var entries: [Entry] = []
    var byIdentity: [String: Entry] = [:]
    /// Identities on each page, folder contents included.
    var pageItems: [Set<String>] = []
    /// Item order per dock, page and folder.
    var containers: [(key: Container, ids: [String])] = []
    private var folderPlaces: [String: Place] = [:]

    /// `renamed` maps a renamed folder's name to its old one, which its identity keeps.
    init(_ layout: Layout, renamed: [String: String] = [:], appNames: [String: String] = [:]) {
        let names = layout.appNames.merging(appNames) { own, _ in own }
        var seen: [String: Int] = [:]

        func add(_ items: [Item], _ list: Place.List, folder: (id: String, name: String)?) -> [String] {
            var ids: [String] = []
            for item in items {
                var base = item.identity
                var renamedFrom: String?
                if case .folder = item.kind, let old = renamed[item.displayName ?? ""] {
                    base = "folder:\(old)"
                    renamedFrom = old
                }
                let count = seen[base, default: 0] + 1
                seen[base] = count
                let id = count == 1 ? base : "\(base)#\(count)"
                var size: String?
                if case .widget(_, let gridSize) = item.kind { size = gridSize }
                let entry = Entry(identity: id, base: base, name: layout.title(of: item, appNames: names),
                                  place: Place(list, folder: folder?.name), folder: folder?.id, size: size,
                                  renamedFrom: renamedFrom)
                entries.append(entry)
                byIdentity[id] = entry
                ids.append(id)
                if case .folder(let pages) = item.kind {
                    let name = item.displayName ?? "Folder"
                    folderPlaces[id] = Place(list, folder: name)
                    var inner: [String] = []
                    for (index, page) in pages.enumerated() {
                        if index > 0 { inner.append(Self.pageBreak) }
                        inner += add(page, list, folder: (id, name))
                    }
                    containers.append((.folder(id), inner))
                    ids += inner.filter { $0 != Self.pageBreak }
                }
            }
            return ids
        }

        let dockIDs = add(layout.dock, .dock, folder: nil)
        containers.insert((.dock, dockIDs.filter { byIdentity[$0]?.folder == nil }), at: 0)
        for (index, page) in layout.pages.enumerated() {
            let ids = add(page, .page(index), folder: nil)
            pageItems.append(Set(ids))
            containers.append((.page(index), ids.filter { byIdentity[$0]?.folder == nil }))
        }
    }

    func place(of container: Container) -> Place {
        switch container {
        case .dock: Place(.dock)
        case .page(let index): Place(.page(index))
        case .folder(let id): folderPlaces[id] ?? Place(.dock)
        }
    }

    /// The order of the kept items, with folder page breaks between them and none at the ends.
    static func order(_ ids: [String], keeping kept: Set<String>) -> [String] {
        var result: [String] = []
        for id in ids {
            if id == pageBreak {
                if let last = result.last, last != pageBreak { result.append(id) }
            } else if kept.contains(id) {
                result.append(id)
            }
        }
        if result.last == pageBreak { result.removeLast() }
        return result
    }
}
