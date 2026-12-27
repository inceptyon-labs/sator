import CIDevice
import Foundation

/// SpringBoard services: the Home Screen layout, icons, wallpaper and grid metrics.
public final class SpringBoardClient {
    private let handle: OpaquePointer
    private let connection: DeviceConnection

    public init(_ connection: DeviceConnection) throws {
        var client: OpaquePointer?
        switch connection.backing {
        case .provider(let provider):
            try check(springboard_services_connect(provider, &client), "SpringBoard connect")
        case .tunnel(let adapter, let handshake):
            try check(springboard_services_connect_rsd(adapter, handshake, &client), "SpringBoard connect")
        }
        guard let client else { throw IDeviceError("SpringBoard connect", message: "no client returned") }
        handle = client
        self.connection = connection
    }

    deinit {
        springboard_services_free(handle)
    }

    /// getIconState format 2 as a binary plist: `[dock, page1, ...]`, exactly as SpringBoard sent it.
    public func iconState() throws -> Data {
        var bytes: UnsafeMutablePointer<UInt8>?
        var length: UInt = 0
        try check(springboard_services_get_icon_state(handle, "2", &bytes, &length), "read layout")
        return takeBytes(UnsafeMutableRawPointer(bytes), Int(length))
    }

    /// Sends setIconState with a plist `{buttonBar, iconLists, ignored}`.
    /// SpringBoard closes the connection afterwards; read back on a new one.
    public func setIconState(_ payload: Data) throws {
        try Self.validateIconStatePayload(payload)
        try payload.withUnsafeBytes { raw in
            try check(springboard_services_set_icon_state(
                handle, raw.baseAddress?.assumingMemoryBound(to: UInt8.self), UInt(raw.count), nil), "write layout")
        }
    }

    /// A write must carry the dock, the pages and the `ignored` list. Without `ignored`,
    /// SpringBoard moves every App Library app onto Home Screen pages.
    public static func validateIconStatePayload(_ payload: Data) throws {
        let value = try? PropertyListSerialization.propertyList(from: payload, format: nil)
        guard let dict = value as? [String: Any],
              dict["buttonBar"] is [Any],
              dict["iconLists"] is [Any],
              let ignored = dict["ignored"] as? [Any], ignored.allSatisfy({ $0 is String }) else {
            throw IDeviceError("write layout", message: "payload must be {buttonBar, iconLists, ignored}")
        }
    }

    /// The app's icon as PNG data.
    public func iconPNG(bundleID: String) throws -> Data {
        var bytes: UnsafeMutableRawPointer?
        var length = 0
        try check(springboard_services_get_icon(handle, bundleID, &bytes, &length), "icon \(bundleID)")
        return takeBytes(bytes, length)
    }

    /// The Home Screen wallpaper preview as PNG data.
    public func homeScreenWallpaperPNG() throws -> Data {
        var bytes: UnsafeMutableRawPointer?
        var length = 0
        try check(springboard_services_get_home_screen_wallpaper_preview(handle, &bytes, &length), "wallpaper")
        return takeBytes(bytes, length)
    }

    /// Grid and icon metrics as a binary plist dictionary.
    public func iconMetrics() throws -> Data {
        var metrics: plist_t?
        try check(springboard_services_get_homescreen_icon_metrics(handle, &metrics), "icon metrics")
        guard let metrics else { throw IDeviceError("icon metrics", message: "none returned") }
        defer { plist_free(metrics) }
        return try plistData(metrics)
    }
}
