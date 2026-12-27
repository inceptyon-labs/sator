import CIDevice
import Foundation

/// Swift wrapper over idevice's C FFI. Types here are not thread-safe: keep each
/// connection and its clients on one serial executor (DeviceService does).
public enum IDevice {
    /// Name idevice registers with usbmuxd and the device for our connections and pairings.
    static let label = "Sator"

    /// Call once at launch. idevice logs warnings to stderr. Never raise the level: some of
    /// its debug output includes pairing records.
    public static func configureLogging() {
        _ = idevice_init_logger(Warn, Disabled, nil)
    }
}

public struct IDeviceError: Error, CustomStringConvertible, Sendable {
    public let operation: String
    public let code: Int32?
    public let subCode: Int32?
    public let message: String

    public init(_ operation: String, code: Int32? = nil, subCode: Int32? = nil, message: String) {
        self.operation = operation
        self.code = code
        self.subCode = subCode
        self.message = message
    }

    public var description: String {
        "\(operation) failed" + (code.map { " (code \($0))" } ?? "") + ": \(message)"
    }

    /// idevice's IdeviceError::Timeout.
    public var isTimeout: Bool { code == 109 }

    /// The device is locked, and what was asked for needs it unlocked. Lockdown's own word for it
    /// arrives as an unknown error when a service is started.
    public var isLocked: Bool { code == 32 || message.contains("PasswordProtected") }

    /// RemotePairingError::PeerNotVerified, from Scripts/idevice/upstream-fixes.patch: what
    /// answered, over Wi-Fi or through usbmuxd, couldn't prove it is the paired device.
    public var isUnverifiedPeer: Bool { code == 103 && subCode == 8 }
}

/// Throws and frees an FFI error, if there is one.
func check(_ err: UnsafeMutablePointer<IdeviceFfiError>?, _ operation: String) throws {
    guard let err else { return }
    let message = err.pointee.message.map { String(cString: $0) } ?? "no message"
    let (code, subCode) = (err.pointee.code, err.pointee.sub_code)
    idevice_error_free(err)
    throw IDeviceError(operation, code: code, subCode: subCode, message: message)
}

// MARK: - plist bridging (binary plist Data at the Swift boundary)

func plistData(_ plist: plist_t) throws -> Data {
    var bytes: UnsafeMutablePointer<UInt8>?
    var length: UInt = 0
    try check(sator_plist_to_bin(plist, &bytes, &length), "serialize plist")
    return takeBytes(UnsafeMutableRawPointer(bytes), Int(length))
}

/// The caller frees the result with plist_free.
func makePlist(_ data: Data) throws -> plist_t {
    var out: plist_t?
    let result = data.withUnsafeBytes { raw in
        plist_from_bin(raw.baseAddress?.assumingMemoryBound(to: CChar.self), UInt32(raw.count), &out)
    }
    guard result == PLIST_ERR_SUCCESS, let out else {
        throw IDeviceError("plist_from_bin", message: "not a valid property list")
    }
    return out
}

/// Copies and frees a byte buffer idevice allocated.
func takeBytes(_ pointer: UnsafeMutableRawPointer?, _ length: Int) -> Data {
    guard let pointer else { return Data() }
    let data = Data(bytes: pointer, count: length)
    idevice_data_free(pointer.assumingMemoryBound(to: UInt8.self), UInt(length))
    return data
}
