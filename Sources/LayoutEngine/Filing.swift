import Foundation

/// Where a new app goes: by its App Store category or the app itself.
public struct FilingRule: Codable, Hashable, Identifiable, Sendable {
    public enum Match: Codable, Hashable, Sendable {
        case category(String)
        case app(bundleID: String, name: String)
    }

    public enum Destination: Codable, Hashable, Sendable {
        case folder(String)
        case page(Int)
        case appLibrary
    }

    public var id = UUID()
    public var match: Match
    public var destination: Destination

    public init(match: Match, destination: Destination) {
        self.match = match
        self.destination = destination
    }

    /// A rule for the app wins over one for its category; the first of each kind counts.
    /// Nil leaves the app where iOS put it.
    public static func destination(for bundleID: String, category: String?, rules: [FilingRule],
                                   othersToLibrary: Bool) -> Destination? {
        let forApp = rules.first { if case .app(let id, _) = $0.match { id == bundleID } else { false } }
        let forCategory = rules.first { if case .category(let name) = $0.match { name == category } else { false } }
        return (forApp ?? forCategory)?.destination ?? (othersToLibrary ? .appLibrary : nil)
    }

    /// The App Store's categories for apps, as its lookup names them ("Book", not "Books").
    public static let categories = [
        "Book", "Business", "Developer Tools", "Education", "Entertainment", "Finance", "Food & Drink",
        "Games", "Graphics & Design", "Health & Fitness", "Lifestyle", "Magazines & Newspapers", "Medical",
        "Music", "Navigation", "News", "Photo & Video", "Productivity", "Reference", "Shopping",
        "Social Networking", "Sports", "Travel", "Utilities", "Weather",
    ]
}

extension EditableLayout {
    /// Moves an app, or adds it from the App Library, to where a rule sends it. A folder
    /// that isn't there is made where the app is on a page, or else at the end of the last page.
    /// Returns false when the app was already there.
    @discardableResult
    public mutating func file(_ bundleID: String, offloaded: Bool, to destination: FilingRule.Destination) throws -> Bool {
        if toDelete.contains(where: { $0.appID == bundleID }) {
            throw EditError("It's in To Delete.")
        }
        let placed = (dock + pages.flatMap(\.entries) + parked).flatMap { [$0] + $0.contents }
        let current = placed.first { $0.appID == bundleID }?.id
        let app = Item.app(bundleID, offloaded: offloaded)
        switch destination {
        case .appLibrary:
            guard let current else { return false }
            remove([current])
        case .page(let number):
            guard pages.indices.contains(number - 1) else { throw EditError("There's no page \(number).") }
            if let current, case .page(number - 1, _)? = spot(of: current) { return false }
            _ = try place(current, or: app, at: .end(.page(number - 1)))
        case .folder(let name):
            guard let folder = folder(named: name) else {
                try fileInNewFolder(named: name, current, or: app)
                return true
            }
            if let current, case .folder(folder.id, _, _)? = spot(of: current) { return false }
            _ = try place(current, or: app, at: .end(.folder(folder.id, page: nil)))
        }
        return true
    }

    private func folder(named name: String) -> Entry? {
        (dock + pages.flatMap(\.entries)).first {
            $0.isFolder && $0.item.displayName?.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    /// Moves the entry the app has now, or adds the app if it has none. Returns its entry id.
    private mutating func place(_ current: Int?, or app: Item, at target: Target) throws -> Int {
        if let current {
            try move([current], to: target)
            return current
        }
        return try add([app], to: target)[0]
    }

    private mutating func fileInNewFolder(named name: String, _ current: Int?, or app: Item) throws {
        var copy = self
        let id: Int
        if let current, case .page? = spot(of: current) {
            id = current
        } else if let last = pages.indices.last, let added = try? copy.place(current, or: app, at: .end(.page(last))) {
            id = added
        } else {
            copy = self
            id = try copy.place(current, or: app, at: .newPage(pages.count))
        }
        _ = try copy.makeFolder(named: name, from: [id])
        self = copy
    }
}

extension LayoutDiff {
    /// Where the changes are: "page 4 changed", "pages 2 and 4 changed", "the dock changed".
    public var changedPlaces: [String] {
        var pages = Set<Int>()
        var dock = false
        // A place in the old layout counts under the page that continues it.
        func mark(_ list: Place.List, old: Bool) {
            switch list {
            case .dock: dock = true
            case .page(let page) where old: if let now = newPage(continuing: page) { pages.insert(now) }
            case .page(let page): pages.insert(page)
            }
        }
        for change in changes {
            switch change.kind {
            case .removed: mark(change.place.list, old: true)
            case .moved(let from):
                mark(change.place.list, old: false)
                mark(from.list, old: true)
            default: mark(change.place.list, old: false)
            }
        }
        var pieces: [String] = []
        switch pages.count {
        case 0: break
        case 1: pieces.append("page \(pages.first! + 1) changed")
        case 2: pieces.append("pages \(pages.sorted().map { "\($0 + 1)" }.joined(separator: " and ")) changed")
        default: pieces.append("\(pages.count) pages changed")
        }
        if !removedPages.isEmpty {
            pieces.append(removedPages.count == 1 ? "a page was removed" : "\(removedPages.count) pages were removed")
        }
        if dock { pieces.append("the dock changed") }
        if pieces.isEmpty, !isEmpty { pieces.append("the order changed") }
        return pieces
    }
}
