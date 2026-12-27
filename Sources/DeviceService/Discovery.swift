import Foundation
import IDeviceKit

/// Discovery work that blocks (the usbmuxd socket, Keychain reads) runs here, on its own
/// serial queue, off the main actor and the shared pool.
actor Discovery {
    private let queue = DispatchSerialQueue(label: "com.inceptyon.sator.discovery")
    private let pairings: PairingStore
    private var cachedRecords: [String: Data]?

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    init(pairings: PairingStore) {
        self.pairings = pairings
    }

    func usbmuxDevices() throws -> [UsbmuxDevice] {
        try Usbmux.devices()
    }

    /// Call after a pairing is added or changed.
    func invalidatePairings() {
        cachedRecords = nil
    }

    /// Routes per UDID, and the UDIDs paired for Wi-Fi. A pairing too old to verify its device
    /// still gives a route, so the device stays listed, but it has to be paired again.
    func routes(mux: [UsbmuxDevice], services: [RemotePairingService]) -> (routes: [String: [Route]], paired: Set<String>) {
        let records = pairingRecords()
        let routes = mergeRoutes(mux: mux, services: services, records: records) { record, identifier, tags in
            DeviceConnection.pairing(record, matchesService: identifier, authTags: tags)
        }
        return (routes, Set(records.filter { DeviceConnection.canVerifyDevice($0.value) }.keys))
    }

    private func pairingRecords() -> [String: Data] {
        if let cachedRecords { return cachedRecords }
        do {
            var records: [String: Data] = [:]
            for udid in try pairings.udids() {
                records[udid] = try pairings.load(udid)
            }
            cachedRecords = records
            return records
        } catch {
            // Not cached, so the next rebuild tries the Keychain again.
            log.error("reading Wi-Fi pairings failed: \(String(describing: error), privacy: .public)")
            return [:]
        }
    }
}

/// Merges what usbmuxd and Bonjour see into routes per UDID. A Bonjour service gets a Wi-Fi
/// route only if its own authTags match a stored pairing; services are never pooled by
/// identifier first, so an unmatched record can't add addresses to a matched one.
func mergeRoutes(mux: [UsbmuxDevice], services: [RemotePairingService], records: [String: Data],
                 matches: (_ record: Data, _ identifier: String, _ authTags: [String]) -> Bool) -> [String: [Route]] {
    var routes: [String: [Route]] = [:]
    for device in mux {
        routes[device.udid, default: []].append(.usbmux(device))
    }
    var addresses: [String: [Data]] = [:]
    let udids = records.keys.sorted()
    for service in services where !service.identifier.isEmpty && !service.authTags.isEmpty {
        guard let udid = udids.first(where: { matches(records[$0]!, service.identifier, service.authTags) }) else {
            continue
        }
        // A device that changes its service's name is seen under both for a while.
        for address in service.addresses where addresses[udid]?.contains(address) != true {
            addresses[udid, default: []].append(address)
        }
    }
    for (udid, list) in addresses {
        routes[udid, default: []].append(.wifi(addresses: list.sorted { addressRank($0) < addressRank($1) }))
    }
    return routes.mapValues { $0.sorted() }
}

/// IPv4 LAN first, then IPv6, then link-local USB-network addresses (169.254.x.x).
func addressRank(_ address: Data) -> Int {
    guard address.count >= 8 else { return 4 }
    let bytes = Array(address.prefix(8))
    switch Int32(bytes[1]) {
    case AF_INET: return bytes[4] == 169 && bytes[5] == 254 ? 3 : 0
    case AF_INET6: return 1
    default: return 2
    }
}
