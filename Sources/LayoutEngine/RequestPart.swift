import Foundation

/// One part of a request typed in words, such as "games on page 3": which apps, and where they
/// go. The on-device model splits a request into its parts, but it often misreads numbers and
/// mixes up its choices, so whatever a word settles is read here.
public struct RequestPart: Sendable, Hashable {
    public enum Apps: Sendable, Hashable {
        /// The apps opened most, and how many if it says.
        case mostUsed(Int?)
        /// The apps opened least, and how many if it says.
        case leastUsed(Int?)
        /// The apps not opened at all, and how many if it says.
        case notUsed(Int?)
        /// The rest of the apps, or all of them.
        case everything
        /// Apps by name or kind.
        case named
    }

    public enum Place: Sendable, Hashable {
        /// Pages counted from 0.
        case pages(ClosedRange<Int>)
        /// This page and the ones after it, counted from 0.
        case from(Int)
        case last
        case dock
        case library
        /// It doesn't say, or only that they come after the others.
        case unstated
    }

    public enum Grouping: Sendable, Hashable {
        case loose, folders, oneFolder, outOfFolders
    }

    public enum Order: Sendable, Hashable {
        case asIs, name, color, category, usage
    }

    public let text: String
    public var apps: Apps
    public var place: Place
    public var grouping: Grouping
    public var order: Order
    /// "Only": nothing else stays on those pages.
    public let only: Bool
    /// The apps it leaves out, such as "Delta and Waze" in "apps I never use except Delta and Waze".
    public let exceptions: String?
    /// Where the apps are now, when it says so: "from the dock".
    public let source: Place?
    /// Why it can't be done as asked; nil when it can.
    public let issue: Issue?

    public enum Issue: Sendable, Hashable {
        /// It asks for something other than placing apps, such as changing a widget.
        case notPlacing
        /// It says what not to do: "don't touch page 1".
        case negated
        /// It asks about app use over another time than the last four weeks.
        case otherTime
        /// Only a group picked by use can leave apps out.
        case exceptions
        /// It narrows a group down in a way this can't, such as "games" in "unused games".
        case narrowed(String)
        /// A place this group can't go, or come from.
        case place
        /// Pages that aren't next to each other: "pages 1 and 3".
        case pagesApart
        /// A folder in the dock.
        case dockFolder
    }

    public init(_ text: String) { self.init(text, checked: true) }

    /// Looking for an issue reads pieces of the text as parts, which aren't checked again.
    private init(_ text: String, checked: Bool) {
        self.text = text
        let lowercased = text.lowercased().replacing("’", with: "'")
        var t = Self.digits(lowercased)
        only = t.contains(/\b(only|just)\b/)
        exceptions = lowercased.firstMatch(of: /\b(?:except(?: for)?|excluding|but not|but keep|other than|apart from|besides)\b\s*(.*)$/)
            .map { String($0.1.replacing(/\s(?:on|in|to|from)\s.*$/, with: "")) }
        // A name in quotes, such as “Hide and Seek”, says nothing about where it goes.
        t.replace(/["“”][^"“”]*["“”]/, with: "it")
        t.replace(/\b(?:called|named)\s+(?:(?!(?:on|in|at|to|and)\b)\S+(?:\s+|$))+/, with: "called it ")
        // "Move Maps from the dock to page 1": where they are isn't where they go.
        let from = /\bfrom (?:the |my )?(?:dock|app library|(?:first|last|\d+(?:st|nd|rd|th)) page|pages? \d+(?! (?:on|onwards?)\b))/
        source = t.firstMatch(of: from).map { match in
            match.0.contains("dock") ? .dock : match.0.contains("library") ? .library : Self.pages(in: String(match.0)) ?? .unstated
        }
        t.replace(from, with: "")

        let byUse = t.contains(/\b(?:by|sort|order)\b.*\b(?:most[- ]used|use|usage|used)\b/)
        let count = Self.count(in: t)
        apps = Self.apps(in: t, count: count, byUse: byUse)
        place = Self.place(in: t)
        grouping = Self.grouping(in: t, apps: apps)
        order = Self.order(in: t, apps: apps, byUse: byUse)

        issue = !checked ? nil : Self.issue(in: t, text: text, apps: apps, place: place, count: count, exceptions: exceptions, hasSource: source != nil,
                                                 grouping: grouping)
    }

    /// "20 most used", "20 of my least used", "bottom 20", "20 apps I never use".
    /// Not the 1 in "page 1 most used".
    private static func count(in text: String) -> Int? {
        text.replacing(/\bpages? \d+(?: ?(?:-|–|to|through|and|&) ?\d+)?\b/, with: "").firstMatch(of: /\b(?:top|bottom) (\d+)\b|\b(\d+) (?:of )?(?:my |the )?(?:most|least|less|bottom|favou?rite|top|unused|apps)\b/)
            .flatMap { Int($0.1 ?? $0.2 ?? "") }
    }

    /// `byUse`: whether it sorts by use, such as "sort everything by most used".
    private static func apps(in text: String, count: Int?, byUse: Bool) -> Apps {
        let everything = text.contains(/\b(everything|every app|the rest|rest|remaining|others?|all (?:of )?(?:my |the )?(?:other )?(?:apps|pages|folders)|every (?:page|folder))\b|\belse\b/)
        let most = text.contains(/\b(most[- ]used|most[- ]opened|used? (?:the )?most|top (?:\d+|apps)|favou?rites?|every ?day|daily|(?:most )?often|frequent(?:ly)?)\b/)
        if text.contains(/\b(?:least|less)[- ](?:used|opened)\b|\b(?:use|used|open|opened) (?:the )?least\b|\bbottom (?:\d+ )?(?:most|least|used|apps)\b/) {
            return .leastUsed(count)
        }
        if text.contains(/\b(?:never|not|don't|dont|do not|haven't|didn't|rarely|hardly|barely)\b.*\b(?:use|used|open|opened|touch|touched)\b|\bunused\b/) {
            return .notUsed(count)
        }
        if most, !(everything && byUse) { return .mostUsed(count) }
        if everything || text.contains(/^\W*(?:sort|order|alphabeti[sz]e|group|organi[sz]e)\b(?!.*\b(?:apps|them|it|those|these)\b)/) {
            return .everything
        }
        return .named
    }

    private static func place(in text: String) -> Place {
        if text.contains(/\b(?:app library|hide|hidden)\b|\boff (?:of )?(?:my |the )?home ?screen\b|\bremove\b(?!.*\bfolders?\b)/) { return .library }
        if text.contains(/\bdock\b/) { return .dock }
        return pages(in: text) ?? .unstated
    }

    private static func grouping(in text: String, apps: Apps) -> Grouping {
        if text.contains(/\b(?:out of|empty|remove|undo|no|without|break up|take apart)\b.*\bfolders?\b/) { return .outOfFolders }
        if text.contains(/\bfolders\b/) || (apps == .everything && text.contains(/\b(?:group|organi[sz]e)/)) { return .folders }
        return text.contains(/\bfolder\b/) ? .oneFolder : .loose
    }

    private static func order(in text: String, apps: Apps, byUse: Bool) -> Order {
        if text.contains(/\balphabet|\ba ?(?:-|to) ?z\b|\bby name\b/) { return .name }
        if text.contains(/\bcolou?rs?\b/) { return .color }
        if text.contains(/\bcategor(?:y|ies)\b/) { return .category }
        return apps == .everything && byUse ? .usage : .asIs
    }

    private static func issue(in text: String, text original: String, apps: Apps, place: Place, count: Int?,
                              exceptions: String?, hasSource: Bool, grouping: Grouping) -> Issue? {
        if text.contains(/\b(?:widgets?|wallpaper|background|badges?|rename|install)\b/) || DeletionRequest.isMentioned(in: text) { return .notPlacing }
        if isNegated(text) { return .negated }

        let byUse = switch apps {
        case .mostUsed, .leastUsed, .notUsed: true
        case .everything, .named: false
        }
        if byUse, asksOtherTime(text) { return .otherTime }
        if exceptions != nil, !byUse { return .exceptions }
        if count == 0 { return .narrowed("0") }
        if let issue = placeIssue(in: text, apps: apps, place: place, hasSource: hasSource, grouping: grouping) { return issue }
        guard apps != .named else { return nil }
        return unknownWord(in: text, text: original, apps: apps, exceptions: exceptions).map(Issue.narrowed)
    }

    /// Whether it says what not to do.
    private static func isNegated(_ text: String) -> Bool {
        // What's left once "apps I don't use" and the like are out.
        let use = /\b(?:never|not|don't|dont|do not|haven't|have not|didn't)(?: ever| been| even| really)? (?:use|used|open|opened|touch|touched)\b/
        let isUse = text.contains(/\bi (?:never|don't|dont|do not|haven't|have not|didn't)\b/) || text.contains(/\b(?:never|not) (?:been )?(?:used|opened|touched)\b/)
        let rest = (isUse ? text.replacing(use, with: "") : text)
            .replacing(/\b(?:but not|without) .*$/, with: "")
        return rest.contains(/\b(?:don't|dont|do not|never|not|leave|untouched|alone|as (?:it )?is)\b|\bkeep\b.*\b(?:same|where)\b/)
    }

    private static func placeIssue(in text: String, apps: Apps, place: Place, hasSource: Bool, grouping: Grouping) -> Issue? {
        if apps == .everything, place == .dock || place == .last { return .place }
        if place == .dock, grouping == .oneFolder || grouping == .folders { return .dockFolder }
        if case .pages = place, pageList(in: text)?.isRun == false { return .pagesApart }
        if hasSource, apps != .named || place == .library || place == .unstated { return .place }
        return nil
    }

    /// The first word that could narrow down which apps it means.
    private static func unknownWord(in text: String, text original: String, apps: Apps, exceptions: String?) -> String? {
        let named = Set(RequestPart.alsoNamed(in: original, apps: apps, exceptions: exceptions).flatMap { words(digits($0.lowercased())) })
        let shown = text
            .replacing(/\b(?:except|excluding|but not|but keep|other than|apart from|besides)\b.*$/, with: "")
            .replacing(/\b(?:called|named)\b.*$/, with: "")
        return words(shown).first { word in
            !vocabulary.contains(word) && !named.contains(word) && word.contains(where: \.isLetter)
                && word.wholeMatch(of: /\d+(?:st|nd|rd|th)/) == nil
        }
    }

    /// Whether it names a time other than the last four weeks. "Every day" is how often, not when.
    private static func asksOtherTime(_ text: String) -> Bool {
        text.contains(/\b(?:today|yesterday|tonight)\b/)
            || text.matches(of: /\b(?:(\d+|last|past|this|few|several|couple(?: of)?|an?)[ -]?)?(days?|weeks?|wks?|months?|mos?|years?)\b/).contains { match in
                let count = match.1.map(String.init)
                return switch match.2.first {
                case "d": count != nil && count != "28"
                case "w": count != "4"
                case "m": count.map { !["1", "a", "last", "past", "this"].contains($0) } ?? false
                default: true
                }
            }
    }

    private static func words(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    /// The parts of a request, in its own words: it's cut at commas and "and" wherever what comes
    /// before says where it goes. Nil when the words leave a cut open, as in "a folder called Arts
    /// and Crafts".
    public static func split(_ request: String) -> [String]? {
        let request = request.replacing(/[\s.!,]*\bplease[\s.!]*$/.ignoresCase(), with: "")
        guard let pieces = pieces(of: request) else { return nil }
        guard pieces.count > 1 else { return [request] }
        let leading = /^(?:(?:and|then|on|in|the|my) )*(?:pages? \d+|(?:first|second|third|last|\d+(?:st|nd|rd|th)) page|dock)\b/
        if request[pieces[0]].lowercased().contains(leading) {
            return splitByLeadingPlaces(request, pieces, leading)
        }
        return splitByPlacesAfter(request, pieces, leading)
    }

    /// A request cut at every comma and "and". Nil when a quote isn't closed.
    private static func pieces(of request: String) -> [Range<String.Index>]? {
        // A name in quotes is never cut.
        let quotes = request.matches(of: /["“][^"“”]*["”]/).map(\.range)
        guard request.count(where: { "\"“”".contains($0) }) == quotes.count * 2 else { return nil }
        let cuts = request.matches(of: /\s*(?:[,;]|\.(?=\s))\s*(?:(?:and|but|then)\s+)*|\s+(?:and\s+then|and|but|then)\s+/.ignoresCase()).map(\.range)
            .filter { cut in !quotes.contains { $0.overlaps(cut) } }
        var pieces: [Range<String.Index>] = []
        var start = request.startIndex
        for cut in cuts + [request.endIndex..<request.endIndex] {
            if start < cut.lowerBound { pieces.append(start..<cut.lowerBound) }
            start = cut.upperBound
        }
        return pieces
    }

    /// Splits "games on page 2 and hide the rest", where each place comes after its apps: a part
    /// goes on until it says where it goes.
    private static func splitByPlacesAfter(_ request: String, _ pieces: [Range<String.Index>], _ leading: Regex<Substring>) -> [String]? {
        var parts: [Range<String.Index>] = []
        var open: Range<String.Index>?
        for (i, piece) in pieces.enumerated() {
            let text = request[piece].lowercased()
            if open == nil, let last = parts.last {
                guard let goesOn = goesWithPartBefore(text, leading) else { return nil }
                if goesOn {
                    parts[parts.count - 1] = last.lowerBound..<piece.upperBound
                    continue
                }
            } else if text.contains(leading) {
                return nil
            }
            if i < pieces.count - 1, hasOpenName(text) { return nil }
            let part = RequestPart(String(request[piece]), checked: false)
            if let open, !canGoOn(RequestPart(String(request[open]), checked: false), with: part) { return nil }
            let whole = (open ?? piece).lowerBound..<piece.upperBound
            if part.isPlaced {
                parts.append(whole)
                open = nil
            } else {
                open = whole
            }
        }
        if let open { return addEnd(open, to: parts, of: request) }
        return parts.map { String(request[$0]) }
    }

    /// Adds the end of a request, which doesn't say where it goes, to the last part. Nil unless
    /// that part leaves it out.
    private static func addEnd(_ end: Range<String.Index>, to parts: [Range<String.Index>], of request: String) -> [String]? {
        // "Hide apps I never use except Delta and Waze", "but keep Signal".
        guard let last = parts.last else { return [request] }
        let whole = last.lowerBound..<end.upperBound
        guard RequestPart(String(request[whole]), checked: false).exceptions != nil else { return nil }
        return (parts.dropLast() + [whole]).map { String(request[$0]) }
    }

    /// Whether a piece is about the part before it, which says where it goes. Nil when that's unclear.
    private static func goesWithPartBefore(_ text: String, _ leading: Regex<Substring>) -> Bool? {
        // "Pages 1 and 2 in folders".
        if text.wholeMatch(of: /(?:pages? )?\d+(?:st|nd|rd|th)?(?: pages?)?(?: (?:in|by|sorted|as)\b.*)?/) != nil { return true }
        guard !text.contains(leading) else { return nil }
        // "And sort them by name" is about the part before.
        guard text.contains(Self.pronoun) else { return false }
        return RequestPart(text, checked: false).place == .unstated ? true : nil
    }

    /// Whether it gives a folder a name that can go on after "and".
    private static func hasOpenName(_ text: String) -> Bool {
        text.contains(/\b(?:called|named)\b(?! ["“])(?!.*\b(?:on|in|at|to) (?:the |my )?(?:\w+ )?(?:page|dock))/)
    }

    /// Whether a part that doesn't say yet where it goes can take in the next piece.
    private static func canGoOn(_ part: RequestPart, with next: RequestPart) -> Bool {
        next.apps == .named && part.grouping == .loose && part.order == .asIs
    }

    /// Whether it says where it goes, or how all the apps are arranged.
    private var isPlaced: Bool {
        place != .unstated || (apps == .everything && (grouping != .loose || order != .asIs))
    }

    private static var pronoun: Regex<Substring> { /\b(?:them|it)\b|\b(?:those|these)$/ }

    /// Splits "page 1 social and news, page 2 work, hide the rest", where each place comes before
    /// its apps: a part goes on until the next place.
    private static func splitByLeadingPlaces(_ request: String, _ pieces: [Range<String.Index>], _ leading: Regex<Substring>) -> [String]? {
        var parts: [Range<String.Index>] = []
        var leads = false, joined = false
        for piece in pieces {
            let text = request[piece].lowercased()
            let part = RequestPart(String(request[piece]), checked: false)
            if text.contains(leading) {
                parts.append(piece)
                (leads, joined) = (true, false)
            } else if part.place != .unstated || part.apps == .everything {
                // In "page 1 social, travel and games last", travel could go with either.
                if joined, part.apps == .named { return nil }
                parts.append(piece)
                (leads, joined) = (false, false)
            } else {
                guard leads, let last = parts.last else { return nil }
                parts[parts.count - 1] = last.lowerBound..<piece.upperBound
                joined = true
            }
        }
        let texts = parts.map { String(request[$0]) }
        // "On page 1 and page 2" leaves a place with no apps.
        guard texts.allSatisfy({ !$0.lowercased().replacing(leading, with: "").replacing(/\bonly\b/, with: "").allSatisfy(\.isWhitespace) }) else { return nil }
        return texts
    }

    /// Whether these parts, as a model split the request, say what it says: no words of their own,
    /// none repeated, no apps with another part's place, and nothing left out but words that carry
    /// no meaning here.
    public static func covers(_ request: String, _ parts: [String]) -> Bool {
        func list(_ text: String) -> [String] { words(text.lowercased().replacing("’", with: "'")) }
        let text = list(request)
        let places: Set<String> = ["page", "pages", "dock", "library", "hide", "last", "folder", "folders"]
        // The part's words come in this order, and skip no place on the way.
        func isInOrder(_ part: [String]) -> Bool {
            text.indices.contains { start in
                guard text[start] == part.first else { return false }
                var at = start + 1
                for word in part.dropFirst() {
                    guard let next = text[at...].firstIndex(of: word),
                          !text[at..<next].contains(where: { places.contains($0) || $0.allSatisfy(\.isNumber) }) else { return false }
                    at = next + 1
                }
                return true
            }
        }
        // A name in quotes keeps them, since they tell it from the words around it.
        func plain(_ text: some StringProtocol) -> String { text.lowercased().replacing(/[“”]/, with: "\"") }
        guard request.matches(of: /["“][^"“”]*["”]/).allSatisfy({ quoted in parts.contains { plain($0).contains(plain(quoted.0)) } }) else { return false }
        let asked = Set(text)
        guard parts.allSatisfy({ isInOrder(list($0)) }) else { return false }
        let said = parts.map { Set(list($0)) }
        let filler: Set<String> = ["a", "also", "and", "can", "could", "for", "have", "i", "i'd", "like", "me", "my", "please", "put", "so",
                                   "the", "then", "to", "want", "would", "you"]
        return !parts.isEmpty && Set(said).count == said.count && said.allSatisfy { !$0.isEmpty && $0.isSubset(of: asked) }
            && asked.subtracting(said.reduce(into: []) { $0.formUnion($1) }).isSubset(of: filler)
    }

    /// The words that can go with apps picked by use, or with all the rest, without changing which
    /// apps those are. Any other, such as "games" in "unused games", would.
    private static let vocabulary = Set("""
        a actually after again all alphabet alphabetical alphabetically alphabetise alphabetize also always an and any anymore anything \
        app apps are as at away back barely be been beginning bottom break but by can category categories color colors colour colours \
        couple daily day days do dock don't dont down each else empty end ever every everyday everything favorite favorites favourite \
        favourites few first fit folder folders for frequent frequently from front get go goes group grouped hardly has have haven't \
        hidden hide home i i'd i'm i've icons in inside into is it items it's its just keep last lately least less library like list look \
        make many me month more most move much my name named names neat neatly need never new next nicely no not now of off often on once \
        one ones only onto open opened or order ordered organise organised organize organized other others out over own page pages part \
        past phone place placed please put rarely really recent recently remaining remove rest right same screen sort sorted sorting \
        spread start stay stuff take tap tapped than that the their them then there these they thing things this those tidy to together \
        top touch touched tuck tucked undo unused up us usage use used useful using want week weeks what whatever when where which while \
        whole will with without would you z
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The apps named beside the ones picked by use, such as "Maps" in "5 most used apps and Maps
    /// on page 1", which the model leaves in one part.
    public var alsoNamed: [String] { Self.alsoNamed(in: text, apps: apps, exceptions: exceptions) }

    private static func alsoNamed(in text: String, apps: Apps, exceptions: String?) -> [String] {
        switch apps {
        case .mostUsed, .leastUsed, .notUsed: break
        case .everything, .named: return []
        }
        guard exceptions == nil else { return [] }
        return text.split(separator: /,|\s(?:and|plus|with)\s/.ignoresCase()).compactMap { piece in
            let name = piece.replacing(/\s(?:on|in|to|at)\s.*$/.ignoresCase(), with: "").trimmingCharacters(in: .whitespaces)
            let part = RequestPart(name, checked: false)
            guard name.contains(where: \.isLetter), part.apps == .named, part.order == .asIs, part.grouping == .loose, part.place == .unstated,
                  !name.lowercased().contains(/\b(?:pages?|first|last|on|in|to|please|thanks|it|them)\b/) else { return nil }
            return name
        }
    }

    /// Number words as digits: "the first two pages" is "the first 2 pages", "third page" "3th page".
    private static func digits(_ text: String) -> String {
        let numbers = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
                       "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
        let ordinals = ["second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        for i in words.indices {
            let word = words[i].trimmingPrefix { !$0.isLetter }
            let core = word.prefix { $0.isLetter }
            guard !core.isEmpty else { continue }
            if let n = numbers.firstIndex(of: String(core)) {
                words[i].replaceSubrange(core.startIndex..<core.endIndex, with: "\(n + 1)")
            } else if let n = ordinals.firstIndex(of: String(core)) {
                words[i].replaceSubrange(core.startIndex..<core.endIndex, with: "\(n + 2)th")
            }
        }
        return words.joined(separator: " ")
    }

    /// The pages in "pages 1 to 3" or "pages 1, 2 and 4", counted from 0, and whether they're all
    /// of the ones between the first and the last.
    private static func pageList(in text: String) -> (pages: ClosedRange<Int>, isRun: Bool)? {
        let list = /\bpages? \d+\b(?:(?: ?, ?(?:(?:and|&) )?| ?(?:-|–|&) ?| (?:to|through|and) )(?:pages? )?\d+\b(?! ?(?:most|least|apps?|of|used|favou?rite|top|unused|bottom)\b))*/
        guard let match = text.firstMatch(of: list) else { return nil }
        var pages: [Int] = []
        for number in match.0.matches(of: /(\D*)(\d+)/) {
            guard let page = Int(number.2), (1...99).contains(page) else { return nil }
            if let last = pages.last, number.1.contains(/-|–|\bto\b|through/) {
                pages += Array(min(last, page - 1)...max(last, page - 1))
            } else {
                pages.append(page - 1)
            }
        }
        guard let first = pages.min(), let last = pages.max() else { return nil }
        return (first...last, Set(pages).count == last - first + 1)
    }

    private static func pages(in text: String) -> Place? {
        func page(_ digits: Substring?) -> Int? { digits.flatMap { Int($0) }.flatMap { (1...99).contains($0) ? $0 - 1 : nil } }

        if let match = text.firstMatch(of: /\bafter (?:the )?(?:page (\d+)|first (?:(\d+) )?pages?)\b/) {
            return .from((page(match.1 ?? match.2) ?? 0) + 1)
        }
        if let match = text.firstMatch(of: /\bfirst (?:(\d+) )?pages?\b/) {
            return .pages(0...(page(match.1) ?? 0))
        }
        if let match = text.firstMatch(of: /\b(?:page (\d+)|(\d+)(?:st|nd|rd|th) page) (?:on|onwards?|and (?:on|onwards?|up|later|after))(?:$|[,.;])/),
           let first = page(match.1 ?? match.2) {
            return .from(first)
        }
        if let list = pageList(in: text) { return .pages(list.pages) }
        if let match = text.firstMatch(of: /\b(\d+)(?:st|nd|rd|th) page\b/), let only = page(match.1) {
            return .pages(only...only)
        }
        if text.contains(/\bup front\b|\b(?:at|in) (?:the )?front\b/) { return .pages(0...0) }
        return text.contains(/\blast page\b|\blast$/) ? .last : nil
    }
}
