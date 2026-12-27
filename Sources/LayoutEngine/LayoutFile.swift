import Foundation

/// UDIDs are hex digits and dashes. Anything else, from an imported file say, is refused
/// before it names a folder.
public func isValidUDID(_ udid: String) -> Bool {
    !udid.isEmpty && udid.count <= 64 && udid.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-") }
}

/// A layout saved to a file: the icon state, and the device it was read from, so it isn't
/// mistaken for another device's layout.
public struct LayoutFile: Sendable {
    static let format = "com.inceptyon.sator.layout"

    public var layout: Layout
    public var udid: String?
    public var deviceName: String?
    public var date: Date?

    public init(layout: Layout, udid: String?, deviceName: String?, date: Date?) {
        self.layout = layout
        self.udid = udid
        self.deviceName = deviceName
        self.date = date
    }

    /// Reads a Sator export, or a bare getIconState plist.
    public init(data: Data) throws {
        let value = try PlistValue(propertyList: data)
        if value.array != nil {
            self.init(layout: try Layout(iconState: value), udid: nil, deviceName: nil, date: nil)
            return
        }
        guard value["format"]?.string == Self.format, let state = value["iconState"] else {
            throw LayoutError("not a Sator layout file")
        }
        let udid = value["udid"]?.string
        if let udid, !isValidUDID(udid) { throw LayoutError("the file's device id isn't a UDID") }
        self.init(layout: try Layout(iconState: state), udid: udid,
                  deviceName: value["deviceName"]?.string, date: value["date"]?.date)
    }

    public func data() throws -> Data {
        var dict: [String: PlistValue] = [
            "format": .string(Self.format),
            "version": .int(1),
            "iconState": layout.iconState
        ]
        dict["udid"] = udid.map(PlistValue.string)
        dict["deviceName"] = deviceName.map(PlistValue.string)
        dict["date"] = date.map(PlistValue.date)
        return try PlistValue.dict(dict).binaryData()
    }
}
