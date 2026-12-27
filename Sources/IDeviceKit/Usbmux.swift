import CIDevice
import Foundation

/// A device Apple's usbmuxd knows about: over a USB cable, or over the network
/// when Finder's "Show this iPhone when on Wi-Fi" is on.
public struct UsbmuxDevice: Sendable, Hashable {
    public enum Link: Sendable, Hashable {
        case usb
        case network
    }

    public let udid: String
    public let muxID: UInt32
    public let link: Link

    public init(udid: String, muxID: UInt32, link: Link) {
        self.udid = udid
        self.muxID = muxID
        self.link = link
    }
}

public enum Usbmux {
    public static func devices() throws -> [UsbmuxDevice] {
        var connection: OpaquePointer?
        try check(idevice_usbmuxd_new_default_connection(0, &connection), "usbmuxd connect")
        defer { idevice_usbmuxd_connection_free(connection) }

        var list: UnsafeMutablePointer<OpaquePointer?>?
        var count: Int32 = 0
        try check(idevice_usbmuxd_get_devices(connection, &list, &count), "usbmuxd device list")
        defer { idevice_usbmuxd_device_list_free(list, count) }

        var devices: [UsbmuxDevice] = []
        for index in 0..<Int(count) {
            guard let device = list?[index], let cString = idevice_usbmuxd_device_get_udid(device) else { continue }
            let udid = String(cString: cString)
            idevice_string_free(cString)
            let link: UsbmuxDevice.Link
            switch idevice_usbmuxd_device_get_connection_type(device) {
            case 1: link = .usb
            case 2: link = .network
            default: continue
            }
            devices.append(UsbmuxDevice(udid: udid, muxID: idevice_usbmuxd_device_get_device_id(device), link: link))
        }
        return devices
    }
}
