import Foundation
import Observation
import OSLog
import Security
import SystemConfiguration

private let log = Logger(subsystem: "com.inceptyon.sator", category: "license")

/// The license that unlocks Apply. Only release builds need one: `SATOR_LICENSING=1` in the
/// environment turns it on, and a build without that is unlocked.
@MainActor
@Observable
final class License {
    static let isRequiredByBuild: Bool = {
        #if SATOR_LICENSING
        true
        #else
        false
        #endif
    }()

    let isRequired: Bool
    private(set) var receipt: LicenseReceipt?
    private(set) var isWorking = false
    /// Why the last activation or deactivation failed, or why a license ended.
    private(set) var problem: String?

    @ObservationIgnored private let server: any LicenseServer
    @ObservationIgnored private let storage: any ReceiptStorage

    init(isRequired: Bool = isRequiredByBuild, server: any LicenseServer = Polar(),
         storage: any ReceiptStorage = KeychainReceiptStorage()) {
        self.isRequired = isRequired
        self.server = server
        self.storage = storage
    }

    var unlocksApply: Bool { !isRequired || receipt != nil }

    /// Loads the license, then checks it with Polar now and once a day.
    func run() async {
        guard isRequired else { return }
        await load()
        while !Task.isCancelled {
            await check()
            try? await Task.sleep(for: .seconds(24 * 60 * 60))
        }
    }

    func load() async {
        do {
            receipt = try await storage.load().map { try JSONDecoder().decode(LicenseReceipt.self, from: $0) }
        } catch {
            problem = "The license couldn't be read. \(error)"
            log.error("loading the license failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Ends the license only when Polar says it's gone, as after a refund. Offline, or when
    /// Polar fails, it stays.
    func check() async {
        guard let checked = receipt else { return }
        do {
            try await server.validate(key: checked.key, activationID: checked.activationID)
        } catch LicenseError.notFound {
            // It may have been replaced while Polar answered.
            guard receipt == checked, !isWorking else { return }
            log.notice("the license isn't valid anymore")
            receipt = nil
            problem = "Your license was refunded, or this Mac was taken off it."
            try? await storage.delete()
        } catch {
            log.error("checking the license failed: \(String(describing: error), privacy: .public)")
        }
    }

    func activate(_ text: String) async {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        do {
            let activation = try await server.activate(key: key, macName: Self.macName)
            let new = LicenseReceipt(key: key, activationID: activation.id, email: activation.email, date: .now)
            do {
                try await storage.save(try JSONEncoder().encode(new))
            } catch {
                // Not kept, so it shouldn't count as one of the license's Macs.
                try? await server.deactivate(key: key, activationID: activation.id)
                throw error
            }
            receipt = new
        } catch {
            problem = "\(error)"
            log.error("activating failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Takes this Mac off the license. It keeps the license when Polar can't be told, since the
    /// Mac would still count.
    func deactivate() async {
        guard let old = receipt, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        do {
            do {
                try await server.deactivate(key: old.key, activationID: old.activationID)
            } catch LicenseError.notFound {
                // Already off it.
            }
            receipt = nil
            try await storage.delete()
        } catch {
            problem = "\(error)"
            log.error("deactivating failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The Mac's name, to tell its Macs apart on Polar's page.
    private static var macName: String {
        SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
    }
}

/// A license activated on this Mac.
struct LicenseReceipt: Codable, Equatable, Sendable {
    let key: String
    let activationID: String
    let email: String?
    let date: Date
}

struct LicenseActivation: Sendable {
    let id: String
    let email: String?
}

/// Checks licenses. `Polar` does, or a stand-in in tests.
protocol LicenseServer: Sendable {
    func activate(key: String, macName: String) async throws -> LicenseActivation
    func validate(key: String, activationID: String) async throws
    func deactivate(key: String, activationID: String) async throws
}

enum LicenseError: Error, Equatable, CustomStringConvertible {
    case notFound, notPermitted, otherApp, unreachable, server(Int)

    var description: String {
        switch self {
        case .notFound: "Polar doesn't know this key, or it was refunded. Copy the whole key from your purchase email."
        case .notPermitted: "This license is on 3 Macs already, or isn't active anymore. Manage Your Macs takes one off."
        case .otherApp: "This key is for another Inceptyon Labs app."
        case .unreachable: "Couldn't reach Polar, which checks licenses. Check the internet connection and try again."
        case .server(let status): "Polar, which checks licenses, had a problem (\(status)). Try again later."
        }
    }
}

protocol ReceiptStorage: Sendable {
    func load() async throws -> Data?
    func save(_ data: Data) async throws
    func delete() async throws
}

/// The receipt in the login Keychain, away from the main actor.
struct KeychainReceiptStorage: ReceiptStorage {
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.inceptyon.sator.license",
            kSecAttrAccount as String: "receipt"
        ]
    }

    func load() async throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return result as? Data
    }

    func save(_ data: Data) async throws {
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        let item: [String: Any] = [kSecValueData as String: data, kSecAttrLabel as String: "Sator license"]
        try check(SecItemAdd(query.merging(item) { $1 } as CFDictionary, nil))
    }

    func delete() async throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        throw KeychainError(description: "Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)")")
    }

    private struct KeychainError: Error, CustomStringConvertible { let description: String }
}
