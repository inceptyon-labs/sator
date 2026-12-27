import LayoutEngine
import SwiftUI

struct ChangeGroup: Identifiable {
    struct Line {
        let symbol: String
        let color: Color
        let text: String
        /// The identity of the item it's about, when it's about one.
        var identity: String?
    }

    let id: Int
    let title: String
    var lines: [Line] = []
}

/// One change, beside the icon of what changed.
struct ChangeLine: View {
    let line: ChangeGroup.Line
    /// Items by identity, for their icons.
    let items: [String: Item]
    let source: IconSource

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 28, height: 28)
            Text(line.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var icon: some View {
        if let item = line.identity.flatMap({ items[$0] }), let app = item.icon {
            IconView(id: app.id, modified: app.modified, title: item.displayName ?? "", size: 26, source: source)
                // White icons, and letters for missing ones, need an edge on a light list.
                .overlay { RoundedRectangle(cornerRadius: 26 * 0.225, style: .continuous).strokeBorder(.primary.opacity(0.12)) }
                .overlay(alignment: .bottomTrailing) { badge }
        } else if line.identity?.hasPrefix("folder:") == true {
            SymbolTile(symbol: "folder.fill", color: .gray, size: 26)
                .overlay(alignment: .bottomTrailing) { badge }
        } else {
            Image(systemName: line.symbol).font(.title3).foregroundStyle(line.color)
        }
    }

    private var badge: some View {
        Image(systemName: line.symbol)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white, line.color)
            .background(Circle().fill(.background).padding(-1))
            // Without this a dark list blends the colors into the icon under them.
            .environment(\.backgroundMaterial, nil)
            .offset(x: 5, y: 4)
    }
}

extension Item {
    /// The icon an item has of its own, or its app's for a widget: what `DeviceAssets` knows it by.
    var icon: (id: String, modified: Date?)? {
        switch kind {
        case .app(let id): (id, raw["iconModDate"]?.date)
        case .offloadedApp(let id): (id, nil)
        case .webClip: raw["displayIdentifier"]?.string.map { ($0, raw["iconModDate"]?.date) }
        case .widget: widgetAppID.map { ($0, nil) }
        case .folder, .unknown: nil
        }
    }
}

extension LayoutEngine.Layout {
    /// Every item, the ones in folders included.
    var allItems: [Item] {
        (dock + pages.flatMap { $0 }).flatMap { item in
            if case .folder(let pages) = item.kind { [item] + pages.flatMap { $0 } } else { [item] }
        }
    }

    /// Every item by identity. A copy of an app gives way to the app, which has a name.
    var itemsByIdentity: [String: Item] {
        Dictionary(allItems.map { ($0.identity, $0) }) { $1.isAppCopy ? $0 : $1 }
    }
}

/// Groups changes under the page they're on now. A removed item goes under the page that
/// continues its old one, or under its removed page. `planned` words them as what Apply will
/// do rather than what happened.
/// `deleting`: bundle ids of apps Apply deletes, which are listed on their own instead.
func changeGroups(_ diff: LayoutDiff, planned: Bool = false, deleting: Set<String> = []) -> [ChangeGroup] {
    var grouping = ChangeGrouping(diff: diff, planned: planned, deleting: deleting)
    for change in diff.changes { grouping.add(change) }
    for page in diff.removedPages {
        grouping.add(.page(page), old: true, "rectangle.slash", .secondary, planned ? "Remove this page" : "Page removed")
    }
    for page in diff.movedPages {
        grouping.add(.page(page), old: false, "rectangle.2.swap", .secondary, planned ? "Move this page" : "Page moved")
    }
    for place in diff.reordered { grouping.add(reordered: place) }
    return grouping.groups.values.sorted { $0.id < $1.id }
}

/// Collects the lines of `changeGroups`.
private struct ChangeGrouping {
    let diff: LayoutDiff
    let planned: Bool
    let deleting: Set<String>
    private(set) var groups: [Int: ChangeGroup] = [:]

    mutating func add(_ list: Place.List, old: Bool, _ symbol: String, _ color: Color, _ text: String, _ identity: String? = nil) {
        let key: Int
        let title: String
        switch list {
        case .dock:
            key = 0
            title = "Dock"
        case .page(let page) where !old:
            key = page + 1
            title = pageTitle(page)
        case .page(let page):
            if let now = diff.newPage(continuing: page) {
                key = now + 1
                title = pageTitle(now)
            } else {
                key = 10_000 + page
                title = "Page \(page + 1), removed"
            }
        }
        groups[key, default: ChangeGroup(id: key, title: title)].lines.append(.init(symbol: symbol, color: color, text: text, identity: identity))
    }

    mutating func add(_ change: LayoutDiff.Change) {
        let folder = change.place.folder
        switch change.kind {
        case .added:
            let text = planned
                ? (kind(change.identity) == "app" ? "Add \(change.name) from the App Library" : "Add \(change.name)")
                : "Added \(change.name)"
            add(change.place.list, old: false, "plus.circle.fill", .green, text + (folder.map { " to \($0)" } ?? ""), change.identity)
        case .removed:
            add(removed: change)
        case .moved(let from):
            add(change.place.list, old: false, "arrow.right.circle.fill", .blue,
                (planned ? "Move " : "Moved ") + change.name + (folder.map { " into \($0)" } ?? "") + ", from \(describe(from))", change.identity)
        case .resized(let from, let to):
            add(change.place.list, old: false, "arrow.up.left.and.arrow.down.right.circle.fill", .orange,
                (planned ? "Resize " : "Resized ") + "\(change.name) from \(from?.capitalized ?? "?") to \(to?.capitalized ?? "?")", change.identity)
        case .renamed(let from):
            add(change.place.list, old: false, "pencil.circle.fill", .purple,
                (planned ? "Rename " : "Renamed ") + "\(from) to \(change.name)", change.identity)
        }
    }

    private mutating func add(removed change: LayoutDiff.Change) {
        // An app going to the App Library is a move, not a deletion.
        if planned, kind(change.identity) == "app" {
            if deleting.contains(String(change.identity.dropFirst("app:".count))) { return }
            add(change.place.list, old: true, "arrow.down.circle.fill", .blue, "Move \(change.name) to the App Library", change.identity)
            return
        }
        let text: String
        if planned {
            text = switch kind(change.identity) {
            case "folder": "Delete the folder \(change.name)"
            case "widget": "Delete the \(change.name) widget"
            case "webclip": "Delete the web clip \(change.name)"
            default: "Delete \(change.name)"
            }
        } else {
            text = "Removed \(change.name)" + (change.place.folder.map { " from \($0)" } ?? "")
        }
        add(change.place.list, old: true, "minus.circle.fill", .red, text, change.identity)
    }

    mutating func add(reordered place: Place) {
        let names = diff.reorderedNames[place] ?? []
        let within = place.folder.map { " within \($0)" } ?? (place.list == .dock ? " within the dock" : " within the page")
        let text = if names.isEmpty {
            // Only the split across a folder's pages changed.
            (planned ? "Change the order" : "Order changed") + (place.folder.map { " in \($0)" } ?? "")
        } else {
            (planned ? "Move " : "Moved ") + listed(names) + within
        }
        add(place.list, old: false, "arrow.up.arrow.down.circle", .secondary, text)
    }

    private func pageTitle(_ page: Int) -> String {
        switch diff.pageOrigins[page] {
        case nil: "Page \(page + 1), new"
        case let old? where old != page: "Page \(page + 1), was page \(old + 1)"
        default: "Page \(page + 1)"
        }
    }

    private func describe(_ place: Place) -> String {
        let list = switch place.list {
        case .dock: "the dock"
        case .page(let page): "page \(page + 1)"
        }
        return place.folder.map { "\($0) on \(list)" } ?? list
    }

    private func kind(_ identity: String) -> String {
        String(identity.prefix { $0 != ":" })
    }
}

/// "Maps", "Maps and Notes", "Maps, Notes and Clock", "Maps, Notes, Clock and 2 more".
func listed(_ names: [String]) -> String {
    let shown = names.count > 4 ? Array(names.prefix(3)) + ["\(names.count - 3) more"] : names
    guard shown.count > 1 else { return shown.first ?? "" }
    return shown.dropLast().joined(separator: ", ") + " and " + shown[shown.count - 1]
}

extension Summary {
    /// What a layout holds, for people: "11 pages · 143 apps, 11 offloaded · 9 folders · 1 widget".
    /// `description` stays as it is for the logs.
    var words: String {
        var parts = [
            count(pageCounts.count, "page"),
            count(apps + offloadedApps, "app") + (offloadedApps > 0 ? ", \(offloadedApps) offloaded" : ""),
            count(folders, "folder"),
            count(widgets, "widget"),
        ]
        if webClips > 0 { parts.append(count(webClips, "web clip")) }
        if unknown > 0 { parts.append("\(unknown) unrecognized") }
        parts.append("\(dockCount) in the dock")
        return parts.joined(separator: " · ")
    }

    /// The part of `words` that fits on a line in the menu.
    var shortWords: String {
        [count(pageCounts.count, "page"), count(apps + offloadedApps, "app"), count(folders, "folder")].joined(separator: " · ")
    }

    private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}
