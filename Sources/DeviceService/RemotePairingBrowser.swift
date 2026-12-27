import Foundation
import OSLog

let log = Logger(subsystem: "com.inceptyon.sator", category: "discovery")

/// A `_remotepairing._tcp` Bonjour service: an iOS 17+ device reachable for Wi-Fi pairing.
public struct RemotePairingService: Sendable, Hashable {
    public let name: String
    /// The TXT record's `identifier`. Not the UDID.
    public let identifier: String
    /// The TXT record's `authTag` values, which prove which paired device published it.
    public let authTags: [String]
    /// sockaddr values, LAN addresses first. While a cable is in, the device also
    /// advertises on the USB network (169.254.x.x); those come last.
    public let addresses: [Data]
}

/// Browses `_remotepairing._tcp` on the main run loop.
@MainActor
final class RemotePairingBrowser: NSObject {
    var onChange: (([RemotePairingService]) -> Void)?

    private let browser = NetServiceBrowser()
    private var found: [String: NetService] = [:]
    private var resolved: [String: RemotePairingService] = [:]
    /// Withdrawn services that `resolved` still holds, by name.
    private var leaving: [String: Task<Void, Never>] = [:]

    /// How long a withdrawn service is kept. An iPhone withdraws its service every few seconds,
    /// for up to 50 s, and still accepts connections in between.
    private static let hold = Duration.seconds(60)

    func start() {
        browser.delegate = self
        browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
    }

    private func publish() {
        onChange?(Array(resolved.values))
    }
}

extension RemotePairingBrowser: @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        leaving.removeValue(forKey: service.name)?.cancel()
        found[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        log.error("Bonjour browse failed: \(errorDict.description, privacy: .public)")
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        log.error("Bonjour resolve of \(sender.name, privacy: .public) failed: \(errorDict.description, privacy: .public)")
        // Try again while the service is still advertised.
        let name = sender.name
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.found[name]?.resolve(withTimeout: 5)
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let name = service.name
        found[name] = nil
        leaving.removeValue(forKey: name)?.cancel()
        guard resolved[name] != nil else { return }
        leaving[name] = Task { [weak self] in
            try? await Task.sleep(for: Self.hold)
            guard let self, !Task.isCancelled else { return }
            leaving[name] = nil
            resolved[name] = nil
            publish()
        }
    }

    func netServiceDidResolveAddress(_ service: NetService) {
        let txt = txtEntries(service.txtRecordData() ?? Data())
        let addresses = (service.addresses ?? []).sorted { addressRank($0) < addressRank($1) }
        resolved[service.name] = RemotePairingService(
            name: service.name,
            identifier: txt.first { $0.key == "identifier" }?.value ?? "",
            authTags: txt.filter { $0.key == "authTag" }.map(\.value),
            addresses: addresses)
        publish()
    }
}

/// Every key=value string in a TXT record. NetService.dictionary(fromTXTRecord:) keeps only
/// one value per key, and a service can publish several authTag entries.
private func txtEntries(_ record: Data) -> [(key: String, value: String)] {
    var entries: [(key: String, value: String)] = []
    var index = record.startIndex
    while index < record.endIndex {
        let length = Int(record[index])
        let start = record.index(after: index)
        let end = record.index(start, offsetBy: length, limitedBy: record.endIndex) ?? record.endIndex
        let entry = String(decoding: record[start..<end], as: UTF8.self)
        if let equals = entry.firstIndex(of: "=") {
            entries.append((String(entry[..<equals]), String(entry[entry.index(after: equals)...])))
        }
        index = end
    }
    return entries
}
