import CIDevice
import Foundation

/// installation_proxy: the apps installed on the device.
public final class InstallationProxyClient {
    private let handle: OpaquePointer
    private let connection: DeviceConnection

    public init(_ connection: DeviceConnection) throws {
        var client: OpaquePointer?
        switch connection.backing {
        case .provider(let provider):
            try check(installation_proxy_connect(provider, &client), "installation_proxy connect")
        case .tunnel(let adapter, let handshake):
            try check(installation_proxy_connect_rsd(adapter, handshake, &client), "installation_proxy connect")
        }
        guard let client else { throw IDeviceError("installation_proxy connect", message: "no client returned") }
        handle = client
        self.connection = connection
    }

    deinit {
        installation_proxy_client_free(handle)
    }

    /// Browse with `options` (a binary plist dictionary); returns one binary plist per app.
    public func browse(options: Data) throws -> [Data] {
        let plist = try makePlist(options)
        defer { plist_free(plist) }
        var list: UnsafeMutablePointer<plist_t?>?
        var count = 0
        try check(installation_proxy_browse(handle, plist, &list, &count), "list apps")
        defer { sator_plist_array_free(list, UInt(count)) }
        return try (0..<count).compactMap { index in
            try list?[index].map(plistData)
        }
    }

    /// Deletes an app and its data. It returns once the phone has finished.
    public func uninstall(bundleID: String) throws {
        try check(installation_proxy_uninstall(handle, bundleID, nil), "delete \(bundleID)")
    }
}
