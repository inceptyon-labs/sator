import Foundation

/// How a phone's apps were used over a span of time, from the files of its app-use history.
public struct AppUseHistory: Sendable, Hashable {
    /// How many times each app was opened, by bundle id.
    public let opens: [String: Int]
    /// When each app last came to the front.
    public let lastOpened: [String: Date]
    /// Whether an app missing from it wasn't opened: every file and record was read, and the
    /// events go from one end of the span to the other without a long gap.
    public let isComplete: Bool

    /// A phone in use has events many times a day.
    private static let longestGap = 2 * 86400.0
    /// The newest event has to be this recent, or the last day's use may not have synced yet.
    private static let latest = 12 * 3600.0

    /// `files` holds nil for a file that couldn't be read.
    public init(files: [Data?], span: ClosedRange<Date>) {
        let read = files.map { $0.map(AppUse.read) }
        let events = read.flatMap { $0?.events ?? [] }.filter { span.contains($0.date) }.sorted { $0.date < $1.date }
        opens = AppUse.opens(events)
        lastOpened = Dictionary(events.filter(\.began).map { ($0.bundleID, $0.date) }) { $1 }
        let times = [span.lowerBound] + events.map(\.date)
        isComplete = read.allSatisfy { $0?.isWhole == true }
            && events.last.map { span.upperBound.timeIntervalSince($0.date) <= Self.latest } == true
            && zip(times, times.dropFirst()).allSatisfy { $1.timeIntervalSince($0) <= Self.longestGap }
    }

    /// Whether this can be the history of a phone with these apps installed: every app opened in
    /// its last day is on it, enough of them to tell, and nearly all from its last three days.
    /// The others may have been deleted since.
    public func matches(installed: Set<String>) -> Bool {
        guard let last = lastOpened.values.max() else { return false }
        func opened(inLast days: Double) -> [String] {
            lastOpened.filter { $0.value > last.addingTimeInterval(-days * 86400) && !$0.key.lowercased().hasPrefix("com.apple.") }.map(\.key)
        }
        let today = opened(inLast: 1), recent = opened(inLast: 3)
        return today.count >= 5 && today.allSatisfy(installed.contains)
            && Double(recent.count { installed.contains($0) }) >= 0.9 * Double(recent.count)
    }
}
