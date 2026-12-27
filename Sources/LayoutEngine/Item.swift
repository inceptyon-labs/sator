import Foundation

/// One entry in a dock, page or folder page, holding SpringBoard's dictionary as read.
public struct Item: Sendable, Hashable {
    public let raw: [String: PlistValue]

    public init(_ value: PlistValue) throws {
        guard let dict = value.dict else { throw LayoutError("icon list entry is not a dictionary") }
        raw = dict
    }

    /// An item from a dictionary: a new folder, or an app brought in from the App Library.
    public init(raw: [String: PlistValue]) {
        self.raw = raw
    }

    public var value: PlistValue { .dict(raw) }

    public var displayName: String? { raw["displayName"]?.string }

    public enum Kind: Sendable, Hashable {
        case app(String)
        /// An offloaded app: SpringBoard sends only displayIdentifier and displayName.
        case offloadedApp(String)
        case webClip(url: String)
        case folder([[Item]])
        case widget(identifier: String, size: String?)
        case unknown
    }

    /// Another copy of an app that's on the Home Screen already. It has an id of its own as its
    /// displayIdentifier, and no name.
    public var isAppCopy: Bool { raw["iconType"]?.string == "app" }

    public var kind: Kind {
        if isAppCopy, let id = raw["bundleIdentifier"]?.string { return .app(id) }
        // Widgets also carry an (empty) iconLists key, so test for them before folders.
        if raw["gridSize"] != nil || raw["elementType"] != nil || raw["iconType"] != nil {
            let keys = ["widgetIdentifier", "containerBundleIdentifier", "bundleIdentifier"]
            let id: String = keys.lazy.compactMap { raw[$0]?.string }.first ?? "widget"
            return .widget(identifier: id, size: raw["gridSize"]?.string)
        }
        if let lists = raw["iconLists"]?.array {
            let pages = lists.map { ($0.array ?? []).compactMap { try? Item($0) } }
            return .folder(pages)
        }
        if let url = raw["webClipURL"]?.string { return .webClip(url: url) }
        if let id = raw["bundleIdentifier"]?.string { return .app(raw["displayIdentifier"]?.string ?? id) }
        if let id = raw["displayIdentifier"]?.string { return .offloadedApp(id) }
        return .unknown
    }

    /// The dictionary as written. A configured widget shows its id only as
    /// userSelectedElementIdentifier; written without uniqueIdentifier, SpringBoard gives it a
    /// new id and its settings are lost. A stack (`elements`) keeps its keys as read.
    var writeValue: PlistValue {
        if case .widget = kind, raw["uniqueIdentifier"] == nil, raw["elements"] == nil,
           let id = raw["userSelectedElementIdentifier"] {
            var copy = raw
            copy["uniqueIdentifier"] = id
            return .dict(copy)
        }
        if case .folder(let pages) = kind {
            var copy = raw
            copy["iconLists"] = .array(pages.map { .array($0.map(\.writeValue)) })
            return .dict(copy)
        }
        return value
    }

    /// The widget itself, or the one a stack shows, as SpringBoard describes it.
    public var shownWidget: [String: PlistValue] {
        guard let elements = raw["elements"]?.array?.compactMap(\.dict) else { return raw }
        let shown = raw["userSelectedElementIdentifier"]?.string
        return elements.first { shown != nil && $0["uniqueIdentifier"]?.string == shown }
            ?? elements.first { $0["containerBundleIdentifier"] != nil } ?? raw
    }

    /// The app a widget comes from.
    public var widgetAppID: String? { shownWidget["containerBundleIdentifier"]?.string }

    /// The id SpringBoard keeps for one widget or web clip, where the read carries it. Two
    /// widgets of one kind, or two web clips of one URL, differ only by this.
    public var instanceID: String? {
        switch kind {
        case .widget, .webClip:
            ["displayIdentifier", "uniqueIdentifier", "userSelectedElementIdentifier"].lazy.compactMap { raw[$0]?.string }.first
        default:
            nil
        }
    }

    /// The form SpringBoard uses for an app in this install state: an offloaded app without
    /// bundleIdentifier, a reinstalled one with it. Other keys stay as read.
    public func inInstallForm(offloaded: Bool) -> Item {
        // How a copy of an offloaded app reads isn't known, so copies stay as read.
        guard !isAppCopy else { return self }
        guard case .app = kind, offloaded else {
            guard case .offloadedApp(let id) = kind, !offloaded else { return self }
            var raw = self.raw
            raw["bundleIdentifier"] = .string(id)
            return Item(raw: raw)
        }
        return Item(raw: raw.filter { ["displayIdentifier", "displayName"].contains($0.key) })
    }

    var signature: String {
        switch kind {
        case .app(let id), .offloadedApp(let id): id
        case .webClip(let url): "webclip(\(url))"
        case .widget(let id, let size): "widget(\(id),\(size ?? "?"))"
        case .folder(let pages):
            "folder(\(displayName ?? ""))[" + pages.map { $0.map(\.signature).joined(separator: ",") }
                .joined(separator: "|") + "]"
        case .unknown: "other(" + raw.keys.sorted().joined(separator: ",") + ")"
        }
    }
}
