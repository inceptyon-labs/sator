import Foundation
import Security

/// Wi-Fi pairing records, one per device UDID, in the login Keychain. Each holds a private key.
public struct PairingStore: Sendable {
    private let service = "com.inceptyon.sator.wifi-pairing"

    public init() {}

    /// The stored record, or nil if there is none. Throws when the Keychain can't be read,
    /// so a locked or inaccessible Keychain isn't mistaken for a missing pairing.
    public func load(_ udid: String) throws -> Data? {
        var query = baseQuery(udid)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw keychainError(status) }
        return result as? Data
    }

    public func save(_ record: Data, for udid: String) throws {
        let query = baseQuery(udid)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: record] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = record
            item[kSecAttrLabel as String] = "Sator Wi-Fi pairing"
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw keychainError(added) }
        } else if status != errSecSuccess {
            throw keychainError(status)
        }
    }

    /// UDIDs that have a stored pairing.
    public func udids() throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw keychainError(status) }
        return (result as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
    }

    private func baseQuery(_ udid: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: udid
        ]
    }

    private func keychainError(_ status: OSStatus) -> Error {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        return DeviceServiceError("Keychain: \(message)")
    }
}

public struct DeviceServiceError: Error, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ description: String) { self.description = description }
}
