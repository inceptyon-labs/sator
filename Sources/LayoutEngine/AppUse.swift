import Foundation

/// An app coming to the front of a phone or leaving it, from the app-use history iCloud syncs
/// between devices (Biome's App.InFocus stream).
public struct AppUse: Sendable, Hashable {
    public let bundleID: String
    public let date: Date
    /// Whether it came to the front.
    public let began: Bool

    public init(bundleID: String, date: Date, began: Bool) {
        self.bundleID = bundleID
        self.date = date
        self.began = began
    }

    /// The events in one of the stream's files. Apple doesn't document the format, so anything
    /// that doesn't read as expected is skipped.
    public static func events(in file: Data) -> [AppUse] { read(file).events }

    /// The events in one of the stream's files, and whether every written record in it was read.
    static func read(_ file: Data) -> (events: [AppUse], isWhole: Bool) {
        let bytes = [UInt8](file)
        guard bytes.count >= 32, bytes.starts(with: Array("SEGB".utf8)) else { return ([], false) }
        let count = Int(int32(bytes, 4))
        guard count >= 0, count <= (bytes.count - 32) / 16 else { return ([], false) }
        guard count > 0 else { return ([], true) }
        // The index runs backward from the end of the file: where each record ends, counted
        // from the header's end, its state and its date.
        let index = (1...count)
            .map { (end: 32 + Int(int32(bytes, bytes.count - 16 * $0)), state: int32(bytes, bytes.count - 16 * $0 + 4)) }
            .sorted { $0.end < $1.end }
        var events: [AppUse] = []
        var isWhole = true
        var start = 32
        for record in index {
            defer { start = (record.end + 3) & ~3 }
            // State 1 is written; the others are deleted. A checksum takes the first 8 bytes.
            guard record.state == 1 else {
                // No state at all is where the end of a file cut short would be read as index.
                if record.state == 0 { isWhole = false }
                continue
            }
            guard start >= 32, start + 8 <= record.end, record.end <= bytes.count,
                  let event = AppUse(message: bytes[(start + 8)..<record.end]) else {
                isWhole = false
                continue
            }
            events.append(event)
        }
        return (events, isWhole)
    }

    /// How many times each app was opened. Coming back to the app that was in front last, as
    /// after unlocking the phone, doesn't count again.
    public static func opens(_ events: [AppUse]) -> [String: Int] {
        var counts: [String: Int] = [:]
        var last: String?
        for event in events.sorted(by: { $0.date < $1.date }) where event.began {
            // StandBy, Today View and the like, which aren't apps.
            guard !event.bundleID.lowercased().hasPrefix("com.apple.springboard") else { continue }
            if event.bundleID != last { counts[event.bundleID, default: 0] += 1 }
            last = event.bundleID
        }
        return counts
    }

    /// A protobuf message: field 3 is whether it came to the front, 4 the date and 6 the bundle id.
    private init?(message: ArraySlice<UInt8>) {
        var reader = MessageReader(rest: message)
        var began: Bool?, date: Date?, id: String?
        while !reader.rest.isEmpty {
            guard let field = reader.next() else { return nil }
            switch field {
            case (3, .varint(let value)):
                began = value != 0
            case (4, .fixed64(let bits)):
                date = Date(timeIntervalSinceReferenceDate: Double(bitPattern: bits))
            case (6, .bytes(let value)):
                guard let text = String(validating: value, as: UTF8.self) else { return nil }
                id = text
            default:
                break
            }
        }
        guard let began, let date, date.timeIntervalSinceReferenceDate.isFinite, let id, !id.isEmpty else { return nil }
        self.init(bundleID: id, date: date, began: began)
    }

    private static func int32(_ bytes: [UInt8], _ at: Int) -> Int32 {
        Int32(bitPattern: bytes[at..<(at + 4)].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    }
}

/// Reads the fields of a protobuf message in order.
private struct MessageReader {
    enum Value {
        case varint(UInt64)
        case fixed64(UInt64)
        case bytes(ArraySlice<UInt8>)
        case fixed32
    }

    var rest: ArraySlice<UInt8>

    /// The next field's number and value; nil when it's cut short or of no known type.
    mutating func next() -> (field: UInt64, value: Value)? {
        guard let key = varint() else { return nil }
        let value: Value? = switch key & 7 {
        case 0: varint().map(Value.varint)
        case 1: take(8).map { .fixed64($0.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) }
        case 2: varint().flatMap { take($0) }.map(Value.bytes)
        case 5: take(4).map { _ in .fixed32 }
        default: nil
        }
        return value.map { (key >> 3, $0) }
    }

    private mutating func varint() -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: UInt64(0), to: 64, by: 7) {
            guard let byte = rest.popFirst() else { return nil }
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return value }
        }
        return nil
    }

    private mutating func take(_ count: UInt64) -> ArraySlice<UInt8>? {
        guard count <= UInt64(rest.count) else { return nil }
        defer { rest = rest.dropFirst(Int(count)) }
        return rest.prefix(Int(count))
    }
}
