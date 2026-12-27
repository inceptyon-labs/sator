import Foundation
import IDeviceKit
import Testing
@testable import DeviceService

private func ipv4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Data {
    // sockaddr_in: len, family, port (2), address (4), zero padding (8)
    Data([16, UInt8(AF_INET), 0xC0, 0x00, a, b, c, d] + [UInt8](repeating: 0, count: 8))
}

/// Stands in for the authTag check: a service matches when it carries the tag "valid".
private func validTag(_ record: Data, _ identifier: String, _ tags: [String]) -> Bool {
    tags.contains("valid")
}

private let records = ["UDID-1": Data([1])]

@Test func unmatchedRecordCannotAddAddressesToAMatchedDevice() {
    let phone = RemotePairingService(name: "phone", identifier: "ID", authTags: ["valid"],
                                     addresses: [ipv4(192, 168, 2, 58)])
    let impostor = RemotePairingService(name: "impostor", identifier: "ID", authTags: ["forged"],
                                        addresses: [ipv4(192, 168, 2, 66)])
    let routes = mergeRoutes(mux: [], services: [phone, impostor], records: records, matches: validTag)
    #expect(routes == ["UDID-1": [.wifi(addresses: [ipv4(192, 168, 2, 58)])]])
}

@Test func servicesWithoutAMatchingPairingGetNoRoute() {
    let other = RemotePairingService(name: "other", identifier: "ID", authTags: ["forged"],
                                     addresses: [ipv4(192, 168, 2, 18)])
    let untagged = RemotePairingService(name: "untagged", identifier: "ID2", authTags: [],
                                        addresses: [ipv4(192, 168, 2, 20)])
    #expect(mergeRoutes(mux: [], services: [other, untagged], records: records, matches: validTag).isEmpty)
    #expect(mergeRoutes(mux: [], services: [other], records: [:], matches: { _, _, _ in true }).isEmpty)
}

@Test func routesMergeByUDIDInPreferenceOrder() {
    let usb = UsbmuxDevice(udid: "UDID-1", muxID: 1, link: .usb)
    let sync = UsbmuxDevice(udid: "UDID-1", muxID: 2, link: .network)
    let wifi = RemotePairingService(name: "phone", identifier: "ID", authTags: ["valid"],
                                    addresses: [ipv4(192, 168, 2, 58)])
    let routes = mergeRoutes(mux: [sync, usb], services: [wifi], records: records, matches: validTag)
    #expect(routes["UDID-1"]?.map(\.transport) == [.usb, .wifiSync, .wifi])
}

@Test func aRenamedServiceLeavesTheRouteUnchanged() {
    let addresses = [ipv4(192, 168, 2, 58), ipv4(169, 254, 10, 2)]
    let old = RemotePairingService(name: "old", identifier: "ID-1", authTags: ["valid"], addresses: addresses)
    let new = RemotePairingService(name: "new", identifier: "ID-2", authTags: ["valid"], addresses: addresses)
    let routes = mergeRoutes(mux: [], services: [old, new], records: records, matches: validTag)
    #expect(routes["UDID-1"] == [.wifi(addresses: addresses)])
}

@Test func lanAddressesComeBeforeUSBNetworkAddresses() {
    let overCable = RemotePairingService(name: "cable", identifier: "ID", authTags: ["valid"],
                                         addresses: [ipv4(169, 254, 10, 2)])
    let overLAN = RemotePairingService(name: "lan", identifier: "ID", authTags: ["valid"],
                                       addresses: [ipv4(192, 168, 2, 58)])
    let routes = mergeRoutes(mux: [], services: [overCable, overLAN], records: records, matches: validTag)
    #expect(routes["UDID-1"] == [.wifi(addresses: [ipv4(192, 168, 2, 58), ipv4(169, 254, 10, 2)])])
}
