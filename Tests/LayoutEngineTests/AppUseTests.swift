import Foundation
import Testing
@testable import LayoutEngine

private func little(_ value: some FixedWidthInteger) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
}

private func message(_ id: String, at seconds: Double, began: Bool) -> [UInt8] {
    // Field 13 stands for the ones Sator doesn't read.
    [3 << 3, began ? 1 : 0] + [4 << 3 | 1] + little(seconds.bitPattern) + [6 << 3 | 2, UInt8(id.utf8.count)] + Array(id.utf8)
        + [13 << 3 | 2, 2, 0, 0]
}

/// A file as Biome writes it: a header, the records, free space, and the index from the end.
private func file(_ records: [(state: Int32, message: [UInt8])]) -> Data {
    var body: [UInt8] = []
    var index: [UInt8] = []
    for record in records {
        while body.count % 4 != 0 { body.append(0) }
        body += [UInt8](repeating: 7, count: 8) + record.message
        index = little(Int32(body.count)) + little(record.state) + little(Double(0).bitPattern) + index
    }
    return Data(Array("SEGB".utf8) + little(Int32(records.count)) + [UInt8](repeating: 0, count: 24)
        + body + [UInt8](repeating: 0, count: 64) + index)
}

@Test func appUseReadsWrittenRecordsAndSkipsTheRest() {
    let data = file([
        (1, message("com.example.Chess", at: 100, began: true)),
        (3, message("com.example.Deleted", at: 110, began: true)),
        (1, [0xFF, 0xFF]),
        (1, message("com.example.Chess", at: 120, began: false))
    ])
    #expect(AppUse.events(in: data) == [
        AppUse(bundleID: "com.example.Chess", date: Date(timeIntervalSinceReferenceDate: 100), began: true),
        AppUse(bundleID: "com.example.Chess", date: Date(timeIntervalSinceReferenceDate: 120), began: false)
    ])
    // Cut short or damaged anywhere, it reads as less, without trapping.
    for length in 0..<data.count { _ = AppUse.events(in: data.prefix(length)) }
    for at in 4..<data.count {
        var damaged = data
        damaged[at] = 0xFF
        _ = AppUse.events(in: damaged)
    }
}

@Test func comingBackToTheSameAppIsNotAnotherOpen() {
    let order = ["Mail", "Mail", "com.apple.springboard.stand-by", "Mail", "Chess", "Mail"]
    let events = order.enumerated().map { AppUse(bundleID: $1, date: Date(timeIntervalSinceReferenceDate: Double($0)), began: true) }
    #expect(AppUse.opens(events.reversed()) == ["Mail": 2, "Chess": 1])
}

@Test func aHistoryIsCompleteOnlyWithoutGapsOrDamage() {
    let day = 86400.0
    let span = Date(timeIntervalSinceReferenceDate: 0)...Date(timeIntervalSinceReferenceDate: 28 * day)
    func days(_ days: some Sequence<Int>) -> Data {
        file(days.map { (1, message("com.example.Mail", at: (Double($0) + 0.9) * day, began: true)) })
    }
    #expect(AppUseHistory(files: [days(0..<14), days(14..<28)], span: span).isComplete)
    // A file missing, damaged or not there leaves days no one can vouch for.
    #expect(!AppUseHistory(files: [days(0..<14), nil], span: span).isComplete)
    #expect(!AppUseHistory(files: [days(0..<28), Data("SEGB".utf8)], span: span).isComplete)
    #expect(!AppUseHistory(files: [days(0..<28), file([(1, [0xFF, 0xFF])])], span: span).isComplete)
    #expect(!AppUseHistory(files: [days(0..<10), days(14..<28)], span: span).isComplete)
    #expect(!AppUseHistory(files: [days(7..<28)], span: span).isComplete)
    #expect(!AppUseHistory(files: [days(0..<20)], span: span).isComplete)
    #expect(!AppUseHistory(files: [], span: span).isComplete)
    // The last day may not have synced.
    #expect(!AppUseHistory(files: [days(0..<27)], span: span).isComplete)
}

@Test func datesThatCantBeAreLeftOut() {
    let span = Date(timeIntervalSinceReferenceDate: 0)...Date(timeIntervalSinceReferenceDate: 1000)
    let odd = file([.infinity, .nan, -5, 5000, 500].map { (1, message("com.example.Mail", at: $0, began: true)) })
    let history = AppUseHistory(files: [odd], span: span)
    #expect(history.opens == ["com.example.Mail": 1])
    #expect(history.lastOpened == ["com.example.Mail": Date(timeIntervalSinceReferenceDate: 500)])
}

@Test func aHistoryBelongsToAPhoneWithItsRecentApps() {
    let span = Date(timeIntervalSinceReferenceDate: 0)...Date(timeIntervalSinceReferenceDate: 28 * 86400)
    let old = [(Int32(1), message("com.example.Gone", at: 100, began: true))]
    let recent = (0..<10).map { (Int32(1), message("com.example.A\($0)", at: 27 * 86400 + Double($0), began: true)) }
    // Opened two days before, so it may have been deleted since.
    let earlier = (0..<2).map { (Int32(1), message("com.example.B\($0)", at: 25 * 86400 + Double($0), began: true)) }
    let history = AppUseHistory(files: [file(old + earlier + recent)], span: span)
    let all = Set((0..<10).map { "com.example.A\($0)" } + ["com.example.B0", "com.example.B1"])
    #expect(history.matches(installed: all))
    #expect(!history.matches(installed: all.subtracting(["com.example.A1"])))
    #expect(history.matches(installed: all.subtracting(["com.example.B0"])))
    #expect(!history.matches(installed: all.subtracting(["com.example.B0", "com.example.B1"])))
    #expect(!AppUseHistory(files: [file(old + recent.prefix(4))], span: span).matches(installed: all))
    #expect(!history.matches(installed: []))
}

@Test func anAppIdThatIsntTextIsDamage() {
    var record = message("com.example.Chess", at: 100, began: true)
    record[record.count - 6] = 0xFF
    let read = AppUse.read(file([(1, record)]))
    #expect(read.events.isEmpty)
    #expect(!read.isWhole)
}

@Test func aFileCutShortIsNotWhole() {
    let whole = file([(1, message("com.example.Mail", at: 100, began: true)), (1, message("com.example.Chess", at: 200, began: true))])
    #expect(AppUse.read(whole).isWhole)
    // Without its index, what's before it is zeros.
    #expect(!AppUse.read(whole.dropLast(32)).isWhole)
}

@Test func fieldsSatorDoesntReadAreSkippedByTheirSize() {
    // A two-byte number, 8 bytes and 4 bytes.
    let others: [[UInt8]] = [[1 << 3, 0x80, 1], [2 << 3 | 1] + little(Int64(5)), [5 << 3 | 5] + little(Int32(5))]
    let known = message("com.example.Chess", at: 100, began: true)
    #expect(AppUse.read(file([(1, others.flatMap { $0 } + known)])).events.map(\.bundleID) == ["com.example.Chess"])
    // One cut short is damage.
    for other in others { #expect(!AppUse.read(file([(1, known + other.dropLast())])).isWhole) }
}
