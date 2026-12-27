import CIDevice
import Foundation
import Testing
@testable import IDeviceKit

// The authTag vector from idevice's own tests (remote_pairing/peer_device.rs).
private let altIRK = Data(base64Encoded: "Mgp6ZGPzXM2ku9br46vsiw==")!
private let serviceIdentifier = "2BE6E510-0325-4365-923E-B14C6F57DB3A"
private let authTag = "kXjlTr2l"

private func hex(_ string: String) -> Data {
    var data = Data()
    var index = string.startIndex
    while index < string.endIndex {
        let next = string.index(index, offsetBy: 2)
        data.append(UInt8(string[index..<next], radix: 16)!)
        index = next
    }
    return data
}

/// A pairing record with the RFC 8032 test 1 Ed25519 key pair, and the test 2 public key as the device's.
private func pairingRecord(altIRK: Data?, hasPeerKey: Bool = true) throws -> Data {
    var record: [String: Any] = [
        "public_key": hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"),
        "private_key": hex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"),
        "identifier": "00000000-0000-0000-0000-000000000000"
    ]
    record["alt_irk"] = altIRK
    if hasPeerKey {
        record["peer_identifier"] = "11111111-1111-1111-1111-111111111111"
        record["peer_public_key"] = hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
    }
    return try PropertyListSerialization.data(fromPropertyList: record, format: .xml, options: 0)
}

@Test func pairingMatchesItsDevicesService() throws {
    let record = try pairingRecord(altIRK: altIRK)
    #expect(DeviceConnection.pairing(record, matchesService: serviceIdentifier, authTags: ["AAAAAAAA", authTag]))
}

@Test func pairingRejectsOtherServices() throws {
    let record = try pairingRecord(altIRK: altIRK)
    #expect(!DeviceConnection.pairing(record, matchesService: serviceIdentifier, authTags: ["AAAAAAAA"]))
    #expect(!DeviceConnection.pairing(record, matchesService: "11111111-2222-3333-4444-555555555555",
                                      authTags: [authTag]))
    #expect(!DeviceConnection.pairing(try pairingRecord(altIRK: nil), matchesService: serviceIdentifier,
                                      authTags: [authTag]))
    #expect(!DeviceConnection.pairing(Data("not a pairing".utf8), matchesService: serviceIdentifier,
                                      authTags: [authTag]))
}

/// Without the device's key nothing can check which device answers, so no connection is tried.
@Test func pairingWithoutTheDevicesKeyIsRefused() throws {
    let old = try pairingRecord(altIRK: altIRK, hasPeerKey: false)
    #expect(try DeviceConnection.canVerifyDevice(pairingRecord(altIRK: altIRK)))
    #expect(!DeviceConnection.canVerifyDevice(old))
    // 192.0.2.1 is reserved for documentation; a connection attempt would time out instead.
    let address = Data([16, UInt8(AF_INET), 0xC0, 0x00, 192, 0, 2, 1] + [UInt8](repeating: 0, count: 8))
    let error = #expect(throws: IDeviceError.self) {
        try DeviceConnection.remotePairing(address: address, pairing: old, timeout: 1)
    }
    #expect(error?.isUnverifiedPeer == true)
}

@Test func plistsCrossTheFFIUnchanged() throws {
    let original: [String: Any] = ["name": "Camera", "date": Date(timeIntervalSince1970: 1_765_555_555.25),
                                   "count": 42, "list": [1, 2, 3]]
    let data = try PropertyListSerialization.data(fromPropertyList: original, format: .binary, options: 0)
    let plist = try makePlist(data)
    defer { plist_free(plist) }
    let back = try PropertyListSerialization.propertyList(from: plistData(plist), format: nil)
    #expect((original as NSDictionary).isEqual(back))
}

@Test func writePayloadMustCarryIgnored() throws {
    func plist(_ value: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }
    try SpringBoardClient.validateIconStatePayload(
        plist(["buttonBar": [Any](), "iconLists": [[Any]](), "ignored": ["com.example.app"]]))
    #expect(throws: IDeviceError.self) {
        try SpringBoardClient.validateIconStatePayload(plist(["buttonBar": [Any](), "iconLists": [[Any]]()]))
    }
    #expect(throws: IDeviceError.self) {
        try SpringBoardClient.validateIconStatePayload(plist([[Any](), [Any]()]))
    }
}
