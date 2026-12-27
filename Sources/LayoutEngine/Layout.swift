import Foundation

/// One device's Home Screen as SpringBoard returns it from getIconState format 2:
/// the dock, then each page. Items keep SpringBoard's dictionaries as read; the
/// engine moves them around and never rebuilds one from parsed fields.
public struct Layout: Sendable, Hashable {
    public var dock: [Item]
    public var pages: [[Item]]

    public init(dock: [Item], pages: [[Item]]) {
        self.dock = dock
        self.pages = pages
    }

    /// Parses getIconState format 2 output: `[dock, page1, page2, ...]`.
    public init(iconState value: PlistValue) throws {
        guard let lists = value.array, let first = lists.first else {
            throw LayoutError("icon state is not a non-empty list of lists")
        }
        func items(_ list: PlistValue) throws -> [Item] {
            guard let entries = list.array else { throw LayoutError("icon list is not a list") }
            return try entries.map(Item.init)
        }
        dock = try items(first)
        pages = try lists.dropFirst().map(items)
    }

    public init(iconState data: Data) throws {
        try self.init(iconState: PlistValue(propertyList: data))
    }

    /// The layout in getIconState format 2 form.
    public var iconState: PlistValue {
        .array([.array(dock.map(\.value))] + pages.map { .array($0.map(\.value)) })
    }

    /// Bundle ids of the apps on the dock, pages and in folders. Widgets and web clips don't count.
    public var visibleAppIDs: Set<String> {
        var ids = Set<String>()
        func walk(_ items: [Item]) {
            for item in items {
                switch item.kind {
                case .app(let id), .offloadedApp(let id): ids.insert(id)
                case .folder(let folderPages): folderPages.forEach(walk)
                case .webClip, .widget, .unknown: break
                }
            }
        }
        walk(dock)
        pages.forEach(walk)
        return ids
    }

    /// The payload for setIconState: `{buttonBar, iconLists, ignored}`.
    ///
    /// `ignored` lists every installed User and System app that isn't placed. SpringBoard
    /// puts any installed app missing from both back on a page, so leaving it out moves
    /// App Library apps onto the Home Screen.
    ///
    /// `pins` holds, per page, the cell of each item placed apart from the others
    /// (SpringBoard id → cell number). They go as fresh page ids in `listUniqueIdentifiers`
    /// plus `listMetadata`, which reads never return. A page with pins must be in screen order.
    public func writePayload(installed: [InstalledApp], pins: [[String: Int]] = [],
                             metrics: HomeScreenMetrics = .phone) -> PlistValue {
        let shown = visibleAppIDs
        let ignored = installed
            .filter { $0.isHomeScreenApp && !shown.contains($0.bundleID) }
            .map(\.bundleID)
            .sorted()
        var payload: [String: PlistValue] = [
            "buttonBar": .array(dock.map(\.writeValue)),
            "iconLists": .array(pages.map { .array($0.map(\.writeValue)) }),
            "ignored": .array(ignored.map(PlistValue.string))
        ]
        if pins.contains(where: { !$0.isEmpty }) {
            let ids = pages.map { _ in UUID().uuidString }
            var metadata: [String: PlistValue] = [:]
            for (index, pagePins) in pins.enumerated() where index < ids.count && !pagePins.isEmpty {
                metadata[ids[index]] = .dict([
                    "fixedLocations": .dict(pagePins.mapValues { .int(Int64($0)) }),
                    "fixedLocationsGridColumns": .int(Int64(metrics.columns)),
                    "fixedLocationsGridRows": .int(Int64(metrics.rows))
                ])
            }
            payload["listUniqueIdentifiers"] = .array(ids.map(PlistValue.string))
            payload["listMetadata"] = .dict(metadata)
        }
        return .dict(payload)
    }

    public var summary: Summary {
        var summary = Summary(dockCount: dock.count, pageCounts: pages.map(\.count))
        func walk(_ items: [Item]) {
            for item in items {
                switch item.kind {
                case .app: summary.apps += 1
                case .offloadedApp: summary.offloadedApps += 1
                case .webClip: summary.webClips += 1
                case .widget: summary.widgets += 1
                case .unknown: summary.unknown += 1
                case .folder(let folderPages):
                    summary.folders += 1
                    folderPages.forEach(walk)
                }
            }
        }
        walk(dock)
        pages.forEach(walk)
        return summary
    }

    /// Item order per list, for comparing a write with its readback.
    public var signature: [[String]] {
        ([dock] + pages).map { $0.map(\.signature) }
    }

    /// Whether the two differ only in what an app update changes by itself: an app's version
    /// and the date of its icon.
    public func differsOnlyInAppVersions(from other: Layout) -> Bool {
        func stripped(_ value: PlistValue) -> PlistValue {
            switch value {
            case .dict(let dict):
                .dict(dict.filter { $0.key != "bundleVersion" && $0.key != "iconModDate" }.mapValues(stripped))
            case .array(let array): .array(array.map(stripped))
            default: value
            }
        }
        func lists(_ layout: Layout) -> [[PlistValue]] {
            ([layout.dock] + layout.pages).map { $0.map { stripped(.dict($0.raw)) } }
        }
        return self != other && lists(self) == lists(other)
    }

    /// One key per page from its items, so something remembered about a page (its pins) is
    /// found again only while the page reads the same.
    public var pageKeys: [String] {
        var seen: [String: Int] = [:]
        return pages.map { page in
            let key = page.map(\.signature).joined(separator: "\n")
            seen[key, default: 0] += 1
            return seen[key] == 1 ? key : "\(key)\n#\(seen[key]!)"
        }
    }
}

public struct Summary: Sendable, Hashable, CustomStringConvertible {
    public var dockCount: Int
    public var pageCounts: [Int]
    public var apps = 0
    public var offloadedApps = 0
    public var webClips = 0
    public var folders = 0
    public var widgets = 0
    public var unknown = 0

    public var description: String {
        func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
        var parts = [
            "dock \(dockCount)",
            count(pageCounts.count, "page"),
            count(apps, "app"),
            count(folders, "folder"),
            count(widgets, "widget")
        ]
        if offloadedApps > 0 { parts.append("\(offloadedApps) offloaded") }
        if webClips > 0 { parts.append(count(webClips, "web clip")) }
        if unknown > 0 { parts.append("\(unknown) unrecognized") }
        return parts.joined(separator: ", ")
    }
}

extension Layout {
    /// The layout with each app in the form SpringBoard uses for it now: an offloaded app
    /// without bundleIdentifier, a reinstalled one with it. Other items are unchanged.
    public func matchingInstallState(_ installed: [InstalledApp]) -> Layout {
        let offloaded = Dictionary(installed.map { ($0.bundleID, $0.isOffloaded) }) { first, _ in first }
        func fix(_ item: Item) -> Item {
            switch item.kind {
            case .app(let id), .offloadedApp(let id):
                guard let isOffloaded = offloaded[id] else { return item }
                return item.inInstallForm(offloaded: isOffloaded)
            case .folder(let pages):
                var raw = item.raw
                raw["iconLists"] = .array(pages.map { .array($0.map { fix($0).value }) })
                return Item(raw: raw)
            default:
                return item
            }
        }
        return Layout(dock: dock.map(fix), pages: pages.map { $0.map(fix) })
    }

    /// Whether each widget and web clip is the same one in both layouts, for layouts with the
    /// same signature. iOS leaves the id out of some reads, so an item without one passes; two
    /// different ids fail, as when two widgets of one kind swapped or one got a new id.
    public func sameWidgetInstances(as other: Layout) -> Bool {
        func ids(_ layout: Layout) -> [String?] {
            func walk(_ items: [Item]) -> [String?] {
                items.flatMap { item -> [String?] in
                    switch item.kind {
                    case .widget, .webClip: [item.instanceID]
                    case .folder(let pages): pages.flatMap(walk)
                    default: []
                    }
                }
            }
            return walk(layout.dock + layout.pages.flatMap { $0 })
        }
        return zip(ids(self), ids(other)).allSatisfy { a, b in a == nil || b == nil || a == b }
    }
}
