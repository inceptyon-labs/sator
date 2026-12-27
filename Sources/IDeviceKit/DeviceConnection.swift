import CIDevice
import Foundation

/// An open route to one device: a usbmuxd provider, or an iOS 17+ Wi-Fi pairing
/// tunnel. Service clients keep their connection alive.
public final class DeviceConnection {
    enum Backing {
        case provider(OpaquePointer)
        case tunnel(adapter: OpaquePointer, handshake: OpaquePointer)
    }

    let backing: Backing

    private init(_ backing: Backing) {
        self.backing = backing
    }

    deinit {
        switch backing {
        case .provider(let provider):
            idevice_provider_free(provider)
        case .tunnel(let adapter, let handshake):
            rsd_handshake_free(handshake)
            adapter_free(adapter)
        }
    }

    /// Connects through usbmuxd (USB, or Finder's Wi-Fi sync).
    public static func usbmux(_ device: UsbmuxDevice) throws -> DeviceConnection {
        DeviceConnection(.provider(try provider(for: device)))
    }

    /// Opens an iOS 17+ Wi-Fi pairing tunnel to `address` (a sockaddr from Bonjour) with an
    /// existing pairing. Fails, without starting pairing setup, if the device rejects the
    /// pairing or can't prove it is the paired one; gives up after `timeout` seconds. Returns the pairing record to store back,
    /// which the handshake may update.
    public static func remotePairing(address: Data, pairing: Data,
                                     timeout: UInt64 = 10) throws -> (DeviceConnection, Data) {
        var storage = try socketAddress(address)
        let record = try pairingRecord(pairing)
        defer { rp_pairing_file_free(record) }
        var adapter: OpaquePointer?
        var handshake: OpaquePointer?
        try withUnsafePointer(to: &storage) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                try check(tunnel_create_rppairing_verified(
                    address, socklen_t(address.pointee.sa_len), IDevice.label, record, timeout,
                    &adapter, &handshake), "Wi-Fi tunnel")
            }
        }
        guard let adapter, let handshake else { throw IDeviceError("Wi-Fi tunnel", message: "no tunnel returned") }
        return (DeviceConnection(.tunnel(adapter: adapter, handshake: handshake)), try pairingBytes(record))
    }

    /// Pairs this Mac with a USB-connected device for Wi-Fi. The device may ask to Trust
    /// this computer. Returns the pairing record, which holds a private key.
    public static func pairOverUSB(_ device: UsbmuxDevice) throws -> Data {
        let provider = try provider(for: device)
        defer { idevice_provider_free(provider) }
        var record: OpaquePointer?
        try check(tunnel_pair_usb(provider, IDevice.label, nil, nil, &record), "Wi-Fi pairing")
        defer { rp_pairing_file_free(record) }
        return try pairingBytes(record)
    }

    /// Whether a `_remotepairing._tcp` service (TXT `identifier` and `authTag` values) belongs
    /// to the device `pairing` was made with. Checked locally, without connecting: a connect
    /// with the wrong record would start pairing setup and show a prompt on that device.
    public static func pairing(_ pairing: Data, matchesService identifier: String, authTags: [String]) -> Bool {
        guard let record = try? pairingRecord(pairing) else { return false }
        defer { rp_pairing_file_free(record) }
        return authTags.contains { rp_pairing_file_matches_auth_tag(record, identifier, $0) }
    }

    /// Whether `pairing` holds the device's key, which a Wi-Fi connection needs to check that the
    /// paired device is the one answering. Records from before the key was kept don't.
    public static func canVerifyDevice(_ pairing: Data) -> Bool {
        guard let record = try? pairingRecord(pairing) else { return false }
        defer { rp_pairing_file_free(record) }
        return rp_pairing_file_has_peer_key(record)
    }

    /// A lockdown value as a binary plist, e.g. "DeviceName" or "UniqueDeviceID".
    public func lockdownValue(_ key: String) throws -> Data {
        var client: OpaquePointer?
        defer { lockdownd_client_free(client) }
        switch backing {
        case .provider(let provider):
            try check(lockdownd_connect(provider, &client), "lockdown connect")
            // Only a session checks that it's the paired device that answers.
            var record: OpaquePointer?
            try check(idevice_provider_get_pairing_file(provider, &record), "pairing record")
            defer { idevice_pairing_file_free(record) }
            try check(lockdownd_start_session(client, record), "lockdown session")
        case .tunnel(let adapter, let handshake):
            try check(lockdownd_connect_rsd(adapter, handshake, &client), "lockdown connect")
        }
        var value: plist_t?
        try check(lockdownd_get_value(client, key, nil, &value), "lockdown \(key)")
        guard let value else { throw IDeviceError("lockdown \(key)", message: "no value") }
        defer { plist_free(value) }
        return try plistData(value)
    }

    // MARK: - helpers

    private static func provider(for device: UsbmuxDevice) throws -> OpaquePointer {
        var address: OpaquePointer?
        try check(idevice_usbmuxd_default_addr_new(&address), "usbmuxd address")
        var provider: OpaquePointer?
        // usbmuxd_provider_new takes ownership of the address.
        try check(usbmuxd_provider_new(address, 0, device.udid, device.muxID, device.link == .usb, IDevice.label, &provider),
                  "usbmuxd provider")
        guard let provider else { throw IDeviceError("usbmuxd provider", message: "no provider returned") }
        return provider
    }

    /// Copies a sockaddr from Bonjour into aligned storage, checking its family and length.
    private static func socketAddress(_ data: Data) throws -> sockaddr_storage {
        var storage = sockaddr_storage()
        let family = data.count >= 2 ? Int32(data[data.startIndex + 1]) : -1
        let expected = family == AF_INET ? MemoryLayout<sockaddr_in>.size
            : family == AF_INET6 ? MemoryLayout<sockaddr_in6>.size : -1
        guard expected > 0, data.count >= expected else {
            throw IDeviceError("Wi-Fi tunnel", message: "unsupported address (\(data.count) bytes, family \(family))")
        }
        withUnsafeMutableBytes(of: &storage) { _ = data.prefix(expected).copyBytes(to: $0) }
        storage.ss_len = UInt8(expected)
        return storage
    }

    private static func pairingRecord(_ data: Data) throws -> OpaquePointer {
        var record: OpaquePointer?
        try data.withUnsafeBytes { raw in
            try check(rp_pairing_file_from_bytes(raw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                                 UInt(raw.count), &record), "read pairing record")
        }
        guard let record else { throw IDeviceError("read pairing record", message: "empty") }
        return record
    }

    private static func pairingBytes(_ record: OpaquePointer?) throws -> Data {
        var bytes: UnsafeMutablePointer<UInt8>?
        var length: UInt = 0
        try check(rp_pairing_file_to_bytes(record, &bytes, &length), "save pairing record")
        return takeBytes(UnsafeMutableRawPointer(bytes), Int(length))
    }
}
