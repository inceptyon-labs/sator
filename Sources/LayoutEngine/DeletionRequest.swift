import Foundation

/// A typed request to queue apps for deletion, such as "delete my 20 least used apps". Deleting
/// loses an app's data, so nothing here is guessed: the whole request has to match one of a few
/// forms, and anything more in it, such as a kind of app or a page, makes it no request at all.
public struct DeletionRequest: Sendable, Hashable {
    /// How many apps, or nil for every app not opened.
    public let count: Int?
    /// Whether only apps not opened at all count, or the least used ones.
    public let unusedOnly: Bool
    /// The apps to keep, as typed: "delta and waze".
    public let exceptions: String?

    /// How many apps "least used" means when it doesn't say.
    public static let leastUsedCount = 10

    /// Whether a request says anything about deleting, wherever it says it.
    public static func isMentioned(in request: String) -> Bool {
        let text = request.lowercased()
        return text.contains(/\b(?:delet|uninstall|eras(?:e|ing)|trash|to[- ]delete|permanent|wip(?:e|ing)\b)/)
            || text.contains(/\b(?:remov(?:e|ing)|take|taking|get(?:ting)? rid of)\b.*\b(?:from|off)(?: of)? (?:the |my |this )?(?:i?phone|device)\b/)
            || text.contains(/\bget(?:ting)? rid of\b(?!(?:(?!\b(?:and|then|but)\b)[^,.;])*\b(?:home ?screen|pages?|dock|folders?)\b)/)
    }

    /// The apps an "except" names, by title: "delta and waze". `titles` are the apps' names as
    /// `title(_:)` gives them. A name that could be read two ways, such as "signal, delta" with an
    /// app called Signal Delta, keeps every app it could mean. `unknown` is what names no app.
    public static func excepted(_ names: String, titles: Set<String>) -> (kept: Set<String>, unknown: String?) {
        let names = names.lowercased()
        var pieces: [Range<String.Index>] = []
        var start = names.startIndex
        for cut in names.matches(of: /\s*[,;&]\s*(?:(?:and|or)\s+)?|\s+(?:and|or)\s+/).map(\.range) + [names.endIndex..<names.endIndex] {
            if start < cut.lowerBound { pieces.append(start..<cut.lowerBound) }
            start = cut.upperBound
        }
        var kept: Set<String> = []
        var found: Set<Int> = []
        for i in pieces.indices {
            for j in i..<pieces.count {
                let name = title(String(names[pieces[i].lowerBound..<pieces[j].upperBound]))
                // "Games" is a kind of app before it's Apple's app of that name.
                let bare = name.replacing(/^(?:the|my)\s/, with: "")
                for name in Set([name, bare].flatMap { [$0, $0.replacing(/\sapp$/, with: "")] }) where name != "games" && titles.contains(name) {
                    kept.insert(name)
                    found.formUnion(i...j)
                }
            }
        }
        let unknown = pieces.indices.first { !found.contains($0) }.map { String(names[pieces[$0]]) }
        return (kept, unknown ?? (pieces.isEmpty ? names : nil))
    }

    /// An app's name as its words, to compare with typed ones.
    public static func title(_ name: String) -> String {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// Nil unless all of the request is understood.
    public init?(_ request: String) {
        var text = request.lowercased().replacing("’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        text.replace(/^(?:(?:please|can you|could you|would you|i want you to|i want to|i'd like to|go ahead and|just|now) )+/, with: "")
        text.replace(/,? please$/, with: "")

        let ending = "for (?:delete|deletion|deleting|uninstalling)|(?:in|to|into) (?:the )?to[- ]delete(?: list| shelf)?"
        var exceptions: String?
        if let match = text.firstMatch(of: /,? (?:except(?: for)?|excluding|but not|but keep|other than|apart from|besides) (.+)$/) {
            var names = String(match.1)
            text = String(text[..<match.range.lowerBound])
            // "Queue the apps I never use except Delta for deletion."
            if let end = names.firstMatch(of: Self.regex(" (?:\(ending))$")) {
                text += names[end.range]
                names = String(names[..<end.range.lowerBound])
            }
            exceptions = names
        }
        self.exceptions = exceptions

        let verb = "(?:queue|put|move|add|mark|send|set)(?: up)?"
        let forms = ["(?:delete|uninstall|erase|trash) (.+)",
                     "\(verb) for (?:delete|deletion|deleting|uninstalling) (.+)",
                     "\(verb) (.+?) (?:\(ending))"]
        guard let object = forms.lazy.compactMap({ text.wholeMatch(of: Self.regex($0))?.output[1].substring }).first else { return nil }

        let number = "(?:(\(Self.numbers.keys.sorted { $0.count > $1.count }.joined(separator: "|"))|\\d+) (?:of )?(?:my |the )?)?"
        let all = "(?:all |all of |any |any of )?(?:my |the )?"
        let used = "(?:used|opened)"
        let least = ["(?:my |the )?\(number)(?:least|less)[- ]\(used)(?: apps?)?",
                     "(?:my |the )?bottom \(number)(?:(?:most|least)[- ])?\(used)(?: apps?)?",
                     "(?:my |the )?bottom \(number)apps",
                     "(?:my |the )?\(number)apps? (?:that |which )?i (?:use|open) (?:the )?least"]
        let ago = "(?: (?:anymore|any more|at all|in (?:the )?(?:last |past )?(?:4|four) weeks))?"
        let unused = ["\(all)\(number)unused apps?",
                      "\(all)\(number)(?:apps?|what|anything) (?:that |which )?i (?:never|don't|dont|do not|haven't|have not|didn't) (?:ever )?(?:use|used|open|opened)\(ago)",
                      "\(all)\(number)apps? (?:not|never) \(used)\(ago)"]
        func match(_ patterns: [String]) -> (count: Int?, one: Bool)?? {
            guard let found = patterns.lazy.compactMap({ object.wholeMatch(of: Self.regex($0)) }).first else { return nil }
            guard let digits = found.output[1].substring else { return .some((nil, object.contains(/\bapp\b/))) }
            guard let count = Self.numbers[String(digits)] ?? Int(digits), count > 0 else { return .some(nil) }
            return .some((count, false))
        }
        if let found = match(least) {
            guard let found else { return nil }
            unusedOnly = false
            count = found.count ?? (found.one ? 1 : Self.leastUsedCount)
        } else if let found = match(unused) {
            // "The unused app" is one app, and nothing says which.
            guard let found, !found.one || object.contains(/\b(?:any|every)\b/) else { return nil }
            unusedOnly = true
            count = found.count
        } else {
            return nil
        }
    }

    /// The apps to queue, by bundle id, least used first. Between apps opened as often: offloaded
    /// ones, then ones only in the App Library, then the furthest from page 1. Only apps the
    /// phone lists as installed by the user count, and none of Apple's. An app listed twice counts once.
    /// - Parameters:
    ///   - positions: Where each app on the Home Screen is, counted from page 1.
    ///   - keeping: Apps that stay whatever their use, such as the dock's.
    public func pick(from installed: [InstalledApp], opens: [String: Int], positions: [String: Int], keeping: Set<String>) -> [String] {
        func rank(_ app: InstalledApp) -> (Int, Int, Int, Int) {
            (opens[app.bundleID] ?? 0, app.isOffloaded ? 0 : 1, positions[app.bundleID] == nil ? 0 : 1, -(positions[app.bundleID] ?? 0))
        }
        var seen = Set<String>()
        let apps = installed.filter {
            seen.insert($0.bundleID).inserted && $0.type == .user && !$0.isHidden && !$0.bundleID.lowercased().hasPrefix("com.apple.") && !keeping.contains($0.bundleID)
                && (!unusedOnly || (opens[$0.bundleID] ?? 0) == 0)
        }.sorted { rank($0) == rank($1) ? $0.bundleID < $1.bundleID : rank($0) < rank($1) }
        return apps.prefix(count ?? apps.count).map(\.bundleID)
    }

    private static let numbers: [String: Int] = {
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                     "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
        return Dictionary(uniqueKeysWithValues: words.enumerated().map { ($1, $0) }).merging(["thirty": 30, "forty": 40, "fifty": 50]) { $1 }
    }()

    private static func regex(_ pattern: String) -> Regex<AnyRegexOutput> { try! Regex(pattern) }
}
