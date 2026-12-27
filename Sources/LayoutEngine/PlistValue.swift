import Foundation

/// A property list value that keeps every type SpringBoard sends, so a layout
/// read from the phone can be written back unchanged.
public enum PlistValue: Sendable, Hashable {
    case string(String)
    case int(Int64)
    /// An integer above Int64.max.
    case uint(UInt64)
    case real(Double)
    case bool(Bool)
    case date(Date)
    case data(Data)
    case array([PlistValue])
    case dict([String: PlistValue])

    public init(propertyList data: Data) throws {
        self = try PlistValue(any: PropertyListSerialization.propertyList(from: data, format: nil))
    }

    public init(any value: Any) throws {
        switch value {
        case let s as String: self = .string(s)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else if CFNumberIsFloatType(n) {
                self = .real(n.doubleValue)
            } else if n.objCType.pointee == CChar(UInt8(ascii: "Q")), n.uint64Value > UInt64(Int64.max) {
                self = .uint(n.uint64Value)
            } else {
                self = .int(n.int64Value)
            }
        case let d as Date: self = .date(d)
        case let d as Data: self = .data(d)
        case let a as [Any]: self = .array(try a.map(PlistValue.init(any:)))
        case let d as [String: Any]: self = .dict(try d.mapValues(PlistValue.init(any:)))
        default: throw LayoutError("unsupported property list value: \(type(of: value))")
        }
    }

    /// The Foundation object PropertyListSerialization writes.
    public var foundationObject: Any {
        switch self {
        case .string(let s): s
        case .int(let i): NSNumber(value: i)
        case .uint(let u): NSNumber(value: u)
        case .real(let r): NSNumber(value: r)
        case .bool(let b): b as NSNumber
        case .date(let d): d
        case .data(let d): d
        case .array(let a): a.map(\.foundationObject)
        case .dict(let d): d.mapValues(\.foundationObject)
        }
    }

    public func binaryData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: foundationObject, format: .binary, options: 0)
    }

    public var string: String? {
        if case .string(let s) = self { s } else { nil }
    }

    public var bool: Bool? {
        if case .bool(let b) = self { b } else { nil }
    }

    public var int: Int64? {
        switch self {
        case .int(let i): i
        case .uint(let u): Int64(exactly: u)
        default: nil
        }
    }

    /// A real, or an integer as a real.
    public var double: Double? {
        switch self {
        case .real(let d): d
        case .int(let i): Double(i)
        default: nil
        }
    }

    public var date: Date? {
        if case .date(let d) = self { d } else { nil }
    }

    public var array: [PlistValue]? {
        if case .array(let a) = self { a } else { nil }
    }

    public var dict: [String: PlistValue]? {
        if case .dict(let d) = self { d } else { nil }
    }

    public subscript(key: String) -> PlistValue? {
        dict?[key]
    }
}

public struct LayoutError: Error, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ description: String) { self.description = description }
}
