import Foundation

/// An app as installation_proxy lists it (browse with ApplicationType Any and ShowPlaceholders).
public struct InstalledApp: Sendable, Hashable {
    public enum AppType: String, Sendable {
        case user = "User"
        case system = "System"
        case other
        /// installation_proxy sent no ApplicationType.
        case missing
    }

    public let bundleID: String
    public let name: String?
    public let type: AppType
    /// Offloaded: the app's data stays, its binary was removed (IsDemotedApp).
    public let isOffloaded: Bool
    /// Part of iOS, and not on the Home Screen or in the App Library.
    public let isHidden: Bool

    public init(bundleID: String, name: String?, type: AppType, isOffloaded: Bool = false, isHidden: Bool = false) {
        self.bundleID = bundleID
        self.name = name
        self.type = type
        self.isOffloaded = isOffloaded
        self.isHidden = isHidden
    }

    public init?(_ value: PlistValue) {
        guard let id = value["CFBundleIdentifier"]?.string else { return nil }
        bundleID = id
        name = value["CFBundleDisplayName"]?.string
        type = value["ApplicationType"]?.string.map { AppType(rawValue: $0) ?? .other } ?? .missing
        isOffloaded = value["IsDemotedApp"]?.bool ?? false
        isHidden = value["SBAppTags"]?.array?.contains(.string("hidden")) ?? false
            || value["SBIconVisibilityDefaultVisible"]?.bool == false
            || Self.unmarkedHiddenIDs.contains(id) || id.hasPrefix("com.apple.Posters.")
    }

    /// iOS doesn't show these either, but nothing in their attributes says so: what runs web apps
    /// from the Home Screen, Field Test, Control Center's TV remote and the Astronomy watch face's
    /// app. Wallpapers' apps, com.apple.Posters.*, are the same.
    private static let unmarkedHiddenIDs: Set = [
        "com.apple.webapp", "com.apple.FTMInternal", "com.apple.TVRemoteApp", "com.apple.NanoUniverse.AegirProxyApp"
    ]

    /// User and System apps are the ones that appear on the Home Screen or in the App Library,
    /// hidden system services included: a write lists them in `ignored` too. An app whose type
    /// is missing counts, since listing an extra app in `ignored` is harmless.
    public var isHomeScreenApp: Bool { type != .other }

    /// Apps offered in the App Library tray.
    public var isShownInLibrary: Bool { isHomeScreenApp && !isHidden }

    /// Attributes to request from installation_proxy for this type.
    public static let browseAttributes = [
        "CFBundleIdentifier", "CFBundleDisplayName", "ApplicationType", "SBAppTags", "SBIconVisibilityDefaultVisible", "IsDemotedApp"
    ]
}
