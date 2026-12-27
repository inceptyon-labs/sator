import LayoutEngine
import SwiftUI

extension Draft {
    /// The item next to `id` that way, and its page, if it's on one. Up from the dock goes to
    /// `keyPage`, the page in view.
    func neighbor(of id: Int, _ direction: MoveCommandDirection, page keyPage: Int) -> (Int, Int?)? {
        switch layout.spot(of: id) {
        case .page(let p, let i)?: neighbor(onPage: p, at: i, direction)
        case .dock(let i)?: neighbor(inDockAt: i, direction, page: keyPage)
        case .parked(let i)?: Self.neighbor(in: layout.parked, at: i, direction)
        case .toDelete(let i)?: Self.neighbor(in: layout.toDelete, at: i, direction)
        default: nil
        }
    }

    private func neighbor(onPage p: Int, at i: Int, _ direction: MoveCommandDirection) -> (Int, Int?)? {
        let layout = self.layout
        let entries = layout.pages[p].entries
        let cell = layout.cells(of: p)[i]
        switch direction {
        case .left:
            if i > 0 { return (entries[i - 1].id, p) }
            return p > 0 ? layout.pages[p - 1].entries.last.map { ($0.id, p - 1) } : nil
        case .right:
            if i + 1 < entries.count { return (entries[i + 1].id, p) }
            return p + 1 < layout.pages.count ? layout.pages[p + 1].entries.first.map { ($0.id, p + 1) } : nil
        case .up:
            return nearest(on: p, from: cell.row, column: cell.column, up: true).map { ($0, p) }
        case .down:
            if let below = nearest(on: p, from: cell.row, column: cell.column, up: false) { return (below, p) }
            guard !layout.dock.isEmpty else { return nil }
            let index = min(layout.dock.count - 1, cell.column * layout.dock.count / max(layout.metrics.columns, 1))
            return (layout.dock[index].id, nil)
        @unknown default:
            return nil
        }
    }

    private func neighbor(inDockAt i: Int, _ direction: MoveCommandDirection, page keyPage: Int) -> (Int, Int?)? {
        guard direction == .up else { return Self.neighbor(in: layout.dock, at: i, direction) }
        guard layout.pages.indices.contains(keyPage) else { return nil }
        let column = i * layout.metrics.columns / max(layout.dock.count, 1)
        return nearest(on: keyPage, from: layout.metrics.rows, column: column, up: true).map { ($0, keyPage) }
    }

    /// In a single row, such as the dock or a shelf, there's only left and right.
    private static func neighbor(in row: [EditableLayout.Entry], at i: Int, _ direction: MoveCommandDirection) -> (Int, Int?)? {
        switch direction {
        case .left: i > 0 ? (row[i - 1].id, nil) : nil
        case .right: i + 1 < row.count ? (row[i + 1].id, nil) : nil
        default: nil
        }
    }

    /// The item on page `p` nearest to `column` in the first row that way from `row`.
    private func nearest(on p: Int, from row: Int, column: Int, up: Bool) -> Int? {
        let placed = zip(layout.pages[p].entries, layout.cells(of: p)).filter { up ? $0.1.row < row : $0.1.row > row }
        return placed.min { a, b in
            (abs(a.1.row - row), abs(a.1.column - column)) < (abs(b.1.row - row), abs(b.1.column - column))
        }?.0.id
    }

    /// Moves the selection one spot that way: in front of the item to the left or above, after
    /// the one to the right or below, and onto the next page at the ends. Returns the page the
    /// selection is on afterwards, which becomes the key page.
    @discardableResult
    func nudge(_ direction: MoveCommandDirection) -> Int? {
        let ids = orderedSelection
        let forward = direction == .right || direction == .down
        guard openFolder == nil, let anchor = forward ? ids.last : ids.first,
              let (next, page) = neighbor(of: anchor, direction, page: keyPage), !selection.contains(next) else { return nil }
        let target = nudgeTarget(from: anchor, to: next, on: page, forward: forward)
        // Presses in a row make one undo step.
        guard edit(coalescing: "nudge \(ids)", { try $0.move(ids, to: target) }) else { return nil }
        cursor = anchor
        showsCursor = true
        guard case .page(let p, _)? = layout.spot(of: anchor) else { return nil }
        keyPage = p
        return p
    }

    private func nudgeTarget(from anchor: Int, to next: Int, on page: Int?, forward: Bool) -> EditableLayout.Target {
        if let page, case .page(let fromPage, _)? = layout.spot(of: anchor), page != fromPage {
            // Onto the next page: its start, or the end of the page before.
            return page > fromPage ? .before(next) : .end(.page(page))
        }
        return forward ? .after(next) : .before(next)
    }
}
