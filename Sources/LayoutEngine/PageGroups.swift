/// Items to put at the start of some pages.
public struct PageGroup: Sendable, Hashable {
    public var ids: [Int]
    /// Pages counted from 0, or nil for after everything else.
    public var pages: ClosedRange<Int>?
    /// Whether what's on those pages now makes way even if there's room.
    public var only: Bool

    public init(_ ids: [Int], pages: ClosedRange<Int>?, only: Bool = false) {
        self.ids = ids
        self.pages = pages
        self.only = only
    }
}

/// What `layOut` has yet to place as it goes through the pages.
private struct Unplaced {
    let groups: [PageGroup]
    let restOn: ClosedRange<Int>?
    /// What's left of each group.
    var queues: [ArraySlice<EditableLayout.Entry>]
    /// What goes on the pages no group is on.
    var others: ArraySlice<EditableLayout.Entry>
    /// What the groups' pages had no room for.
    var spill: [EditableLayout.Entry] = []
}

extension EditableLayout.Entry {
    /// Left in Parking, an app goes to the App Library, but a web clip is lost, as a widget is.
    fileprivate var hasWebClip: Bool { (isFolder ? contents : [self]).contains { $0.isIcon && $0.appID == nil } }
}

extension EditableLayout {
    /// How many icons these pages hold beside their widgets.
    public func iconRoom(on pages: ClosedRange<Int>) -> Int {
        pages.reduce(0) { total, p in
            let widgets = self.pages.indices.contains(p) ? self.pages[p].entries.filter(\.isWidget) : []
            var spans = spans(widgets)
            while arrange(spans, columns: metrics.columns, rows: metrics.rows) != nil { spans.append(Span(columns: 1, rows: 1)) }
            return total + max(0, spans.count - widgets.count - 1)
        }
    }

    /// Lays the pages out around `groups`, wherever their items are now. Widgets stay on their
    /// pages, first, and what a group has no room for goes onto new pages after the last page a
    /// group is on, so that no group's page moves.
    ///
    /// With `rest`, those items and any others on the pages fill the pages no group is on, from
    /// page `restFrom` on. Without it they stay on their pages, after the group, and what no
    /// longer fits goes onto those new pages too, or onto a page before the groups' that would
    /// close up empty. On the pages `restOn`, `rest` goes after the groups there. Gaps close on
    /// the pages this lays out.
    /// Returns how many items went to Parking because the Home Screen ran out of pages.
    @discardableResult
    public mutating func layOut(_ groups: [PageGroup], rest: [Int]? = nil, restFrom: Int = 0, restOn: ClosedRange<Int>? = nil) -> Int {
        var groups = groups
        if rest == nil {
            // After everything else is on the last page.
            let last = max(0, pages.count - 1)
            for g in groups.indices where groups[g].pages == nil { groups[g].pages = last...last }
        }
        var unplaced = Unplaced(groups: groups, restOn: restOn, queues: groups.map { take($0.ids)[...] }, others: take(rest ?? [])[...])
        tidy()
        let claimed = Set(groups.flatMap { $0.pages.map(Array.init) ?? [] })
        let lastClaimed = claimed.max() ?? -1
        let grouped = Set(groups.flatMap(\.ids))
        var overflow = 0
        var out: [Page] = []
        if rest != nil { unplaced.others += pages.flatMap(\.entries).filter { !$0.isWidget } }

        var p = 0
        while p <= max(pages.count - 1, lastClaimed) || !unplaced.others.isEmpty {
            defer { p += 1 }
            let page = pages.indices.contains(p) ? pages[p] : Page()
            guard rest != nil || claimed.contains(p) else {
                out.append(page)
                continue
            }
            var entries = page.entries.filter(\.isWidget)
            if claimed.contains(p) {
                fillGroupPage(&entries, p, from: &unplaced, stays: rest == nil ? page.entries.filter { !$0.isWidget } : [])
                out.append(Page(entries: entries))
                if p == lastClaimed {
                    fillEmptyPages(&out, from: &unplaced.spill, claimed: claimed, grouped: grouped)
                    out += newPages(unplaced.spill[...], overflow: &overflow)
                    unplaced.spill = []
                }
            } else {
                if p >= restFrom { fillRestPage(&entries, from: &unplaced.others, overflow: &overflow) }
                out.append(Page(entries: entries))
            }
        }
        for queue in unplaced.queues { out += newPages(queue, overflow: &overflow) }
        pages = out
        // The first page after every page a group asked for.
        var after = min(pages.count, lastClaimed + 1)
        after -= pages[..<after].count { $0.entries.isEmpty }
        removeEmptyPages()
        let only = Set(groups.filter(\.only).flatMap(\.ids))
        overflow += removePagesPastLast(after: after, grouped: grouped, only: only)
        tidy()
        return overflow
    }

    /// Fills page `p`, which groups are on: after its widgets, the groups' items, then what
    /// `stays` there and has room. What's left after a group's last page goes to `spill`.
    private func fillGroupPage(_ entries: inout [Entry], _ p: Int, from unplaced: inout Unplaced, stays: [Entry]) {
        let groups = unplaced.groups
        for g in groups.indices where groups[g].pages?.contains(p) == true { fill(&entries, from: &unplaced.queues[g]) }
        var stays = stays[...]
        if !groups.contains(where: { $0.only && $0.pages?.contains(p) == true }) {
            fill(&entries, from: &stays)
            if unplaced.restOn?.contains(p) == true { fill(&entries, from: &unplaced.others) }
        }
        for g in groups.indices where groups[g].pages?.upperBound == p {
            unplaced.spill += unplaced.queues[g]
            unplaced.queues[g] = []
        }
        unplaced.spill += stays
    }

    /// Fills a page no group is on.
    private mutating func fillRestPage(_ entries: inout [Entry], from others: inout ArraySlice<Entry>, overflow: inout Int) {
        fill(&entries, from: &others)
        // Too big for an empty page: nothing will take it.
        if entries.isEmpty, let next = others.popFirst() {
            parked.append(next)
            overflow += 1
        }
    }

    /// Puts items that aren't in a group on the empty pages no group is on. An empty page closes
    /// up, which would move the groups' pages after it.
    private func fillEmptyPages(_ out: inout [Page], from spill: inout [Entry], claimed: Set<Int>, grouped: Set<Int>) {
        for q in out.indices where out[q].entries.isEmpty && !claimed.contains(q) {
            var queue = spill.filter { !grouped.contains($0.id) }[...]
            fill(&out[q].entries, from: &queue)
            let placed = Set(out[q].entries.map(\.id))
            spill.removeAll { placed.contains($0.id) }
        }
    }

    /// Takes pages away until there are no more than the Home Screen holds. Their items go where
    /// there's room, on the pages no group is on first. `after` is the first page after the
    /// groups' pages. Returns how many items went to Parking.
    private mutating func removePagesPastLast(after: Int, grouped: Set<Int>, only: Set<Int>) -> Int {
        var after = after
        var overflow = 0
        while pages.count > metrics.maxPages {
            let p = pageToRemove(after: after, grouped: grouped)
            if p < after { after -= 1 }
            let entries = pages.remove(at: p).entries
            var queue = (entries.filter(\.hasWebClip) + entries.filter { !$0.hasWebClip })[...]
            for (ids, onGroups) in [(grouped, false), (only, true)] {
                for q in pages.indices where pages[q].pins.isEmpty && !pages[q].entries.contains(where: { ids.contains($0.id) }) {
                    if onGroups || !queue.isEmpty { fill(&pages[q].entries, from: &queue) }
                }
            }
            swapInWebClips(&queue, grouped: grouped)
            parked += queue
            overflow += queue.count
        }
        return overflow
    }

    /// The last page without widgets makes way, and one after the groups' pages first, so
    /// those keep their numbers.
    private func pageToRemove(after: Int, grouped: Set<Int>) -> Int {
        func hasNoWidget(_ page: Page) -> Bool { !page.entries.contains(where: \.isWidget) }
        func isFree(_ page: Page) -> Bool { hasNoWidget(page) && !page.entries.contains { grouped.contains($0.id) } }
        let later = pages.indices.dropFirst(after)
        return later.last { isFree(pages[$0]) } ?? later.last { hasNoWidget(pages[$0]) }
            ?? pages.lastIndex(where: isFree) ?? pages.lastIndex(where: hasNoWidget) ?? pages.count - 1
    }

    /// Swaps each web clip in `queue` with an app on a page, which makes way for it.
    private mutating func swapInWebClips(_ queue: inout ArraySlice<Entry>, grouped: Set<Int>) {
        for i in queue.indices where queue[i].hasWebClip {
            let isApp = { (entry: Entry) in !entry.isWidget && !entry.hasWebClip && !grouped.contains(entry.id) }
            guard let q = pages.lastIndex(where: { $0.pins.isEmpty && $0.entries.contains(where: isApp) }),
                  let e = pages[q].entries.lastIndex(where: isApp) else { break }
            (queue[i], pages[q].entries[e]) = (pages[q].entries[e], queue[i])
        }
    }

    /// Moves items from the front of `queue` to `entries` while they fit on one page.
    private func fill(_ entries: inout [Entry], from queue: inout ArraySlice<Entry>) {
        while let next = queue.first {
            guard arrange(spans(entries + [next]), columns: metrics.columns, rows: metrics.rows) != nil else { return }
            entries.append(next)
            queue.removeFirst()
        }
    }

    private mutating func newPages(_ entries: ArraySlice<Entry>, overflow: inout Int) -> [Page] {
        var queue = entries
        var out: [Page] = []
        while !queue.isEmpty {
            var page: [Entry] = []
            fill(&page, from: &queue)
            if page.isEmpty {
                parked.append(queue.removeFirst())
                overflow += 1
            } else {
                out.append(Page(entries: page))
            }
        }
        return out
    }
}
