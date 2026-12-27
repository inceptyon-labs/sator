import Foundation

extension EditableLayout {
    /// Removes apps that aren't installed and web clips the phone doesn't have anymore, since
    /// SpringBoard would drop them and the readback wouldn't match. An app offloaded or
    /// reinstalled since the layout was read is written in the form SpringBoard uses for it now.
    /// Returns the names of what was removed.
    public mutating func prune(installed: [InstalledApp], current: Layout) -> [String] {
        let apps = Dictionary(installed.map { ($0.bundleID, $0) }) { first, _ in first }
        let clips = current.webClipIDs
        var gone: [Int] = []
        var names: [String] = []
        for entry in (dock + pages.flatMap(\.entries)).flatMap({ [$0] + $0.contents }) {
            switch entry.item.kind {
            case .app(let id), .offloadedApp(let id):
                // A Safari web app's display id is its own; its bundle id is Safari's.
                if let app = apps[id] ?? entry.item.raw["bundleIdentifier"]?.string.flatMap({ apps[$0] }) {
                    if app.bundleID == id { matchInstallForm(entry, to: app) }
                } else {
                    gone.append(entry.id)
                    names.append(entry.item.displayName ?? id)
                }
            case .webClip:
                if let clip = entry.item.webClipID, !clips.contains(clip) {
                    gone.append(entry.id)
                    names.append(entry.item.displayName ?? "a web clip")
                }
            default:
                break
            }
        }
        remove(gone)
        return names
    }

    private mutating func matchInstallForm(_ entry: Entry, to app: InstalledApp) {
        let offloaded = entry.item.raw["bundleIdentifier"] == nil
        if app.isOffloaded != offloaded {
            replaceItem(entry.id, with: entry.item.inInstallForm(offloaded: app.isOffloaded))
        }
    }
}

extension Layout {
    fileprivate var webClipIDs: Set<String> {
        let items = (dock + pages.flatMap { $0 }).flatMap { [$0] + ($0.kind.folderPages ?? []).flatMap { $0 } }
        return Set(items.compactMap(\.webClipID))
    }
}

extension Item {
    fileprivate var webClipID: String? {
        guard case .webClip(let url) = kind else { return nil }
        return raw["displayIdentifier"]?.string ?? url
    }
}

extension Item.Kind {
    public var folderPages: [[Item]]? {
        if case .folder(let pages) = self { pages } else { nil }
    }
}

extension LayoutDiff {
    /// Gaps the write adds, moves or closes, comparing each page with the one it continues.
    public func pinChanges(from old: (Layout, [[String: Int]]), to new: (Layout, [[String: Int]]),
                           columns: Int, appNames: [String: String] = [:]) -> [String] {
        let names = new.0.appNames.merging(old.0.appNames) { a, _ in a }.merging(appNames) { own, _ in own }
        func title(_ id: String) -> String {
            for layout in [new.0, old.0] {
                for item in layout.dock + layout.pages.flatMap({ $0 }) where item.raw["displayIdentifier"]?.string == id {
                    return layout.title(of: item, appNames: names)
                }
            }
            return names[id] ?? id
        }
        var lines: [String] = []
        for (page, pins) in new.1.enumerated() {
            let origin = page < pageOrigins.count ? pageOrigins[page] : nil
            let before = origin.flatMap { $0 < old.1.count ? old.1[$0] : nil } ?? [:]
            for (id, cell) in pins.sorted(by: { $0.value < $1.value }) where before[id] != cell {
                lines.append("Put \(title(id)) on page \(page + 1), row \(cell / columns + 1), column \(cell % columns + 1)")
            }
            let onPage = Set(new.0.pages[page].compactMap { $0.raw["displayIdentifier"]?.string ?? $0.raw["bundleIdentifier"]?.string })
            for id in before.keys.sorted() where pins[id] == nil && onPage.contains(id) {
                lines.append("Put \(title(id)) back in line on page \(page + 1)")
            }
        }
        return lines
    }
}

extension PlistValue {
    /// Whether a widget, or a stack of them, belongs to one of the apps.
    public func mentions(_ bundleIDs: Set<String>) -> Bool {
        switch self {
        case .dict(let dict):
            if let id = dict["containerBundleIdentifier"]?.string, bundleIDs.contains(id) { return true }
            return dict.values.contains { $0.mentions(bundleIDs) }
        case .array(let array):
            return array.contains { $0.mentions(bundleIDs) }
        default:
            return false
        }
    }
}
