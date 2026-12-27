import Foundation

/// A cell on a page grid, counted from the top left.
public struct Cell: Sendable, Hashable {
    public let column: Int
    public let row: Int

    public init(column: Int, row: Int) {
        self.column = column
        self.row = row
    }
}

/// How many cells an item covers.
public struct Span: Sendable, Hashable {
    public let columns: Int
    public let rows: Int

    public init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
}

extension Item {
    /// The sizes a widget can have on an iPhone, as SpringBoard names them.
    public static let widgetSizes = ["small", "medium", "large"]

    /// Widgets cover cells by their size, no wider than the grid; anything else covers one cell.
    /// An iPad's cells are further apart, so a widget covers half as many each way.
    public func span(on grid: HomeScreenMetrics) -> Span {
        guard case .widget(_, let size) = kind else { return Span(columns: 1, rows: 1) }
        let columns = grid.columns
        if grid.isPad {
            return switch size {
            case "medium": Span(columns: min(2, columns), rows: 1)
            case "large": Span(columns: min(2, columns), rows: 2)
            case "extraLarge": Span(columns: min(4, columns), rows: 2)
            default: Span(columns: 1, rows: 1)
            }
        }
        let span = switch size {
        case "medium": Span(columns: 4, rows: 2)
        case "large": Span(columns: 4, rows: 4)
        case "extraLarge": Span(columns: 8, rows: 4)
        default: Span(columns: 2, rows: 2)
        }
        return Span(columns: min(span.columns, columns), rows: span.rows)
    }
}

extension Cell {
    /// The cell's number in SpringBoard's pins: row by row from 0.
    public func number(columns: Int) -> Int { row * columns + column }

    public init(number: Int, columns: Int) {
        self.init(column: number % columns, row: number / columns)
    }
}

/// Cells for a page's items. A read has no positions, so items fill the grid in order, each
/// at the first free cell where it fits.
public func placeOnGrid(_ spans: [Span], columns: Int) -> [Cell] {
    arrange(spans, columns: columns) ?? []
}

/// Cells for a page's items. Pinned items (by index) take their cells; the rest fill the first
/// free cell where they fit, row by row, in order. Widgets start at an even column, since the
/// phone puts them in the left or right half. Returns nil when the pins overlap or leave the
/// grid, or when an item doesn't fit in `rows` rows.
public func arrange(_ spans: [Span], pins: [Int: Cell] = [:], columns: Int, rows: Int? = nil) -> [Cell]? {
    var taken = Set<Cell>()
    func cells(_ cell: Cell, _ span: Span) -> [Cell] {
        (0..<span.rows).flatMap { r in (0..<span.columns).map { Cell(column: cell.column + $0, row: cell.row + r) } }
    }
    func fits(_ cell: Cell, _ span: Span) -> Bool {
        cell.column >= 0 && cell.row >= 0 && cell.column + span.columns <= columns
            && (rows.map { cell.row + span.rows <= $0 } ?? true)
            && cells(cell, span).allSatisfy { !taken.contains($0) }
    }
    for (index, cell) in pins {
        guard spans.indices.contains(index), fits(cell, spans[index]) else { return nil }
        taken.formUnion(cells(cell, spans[index]))
    }
    var result: [Cell] = []
    for (index, span) in spans.enumerated() {
        if let pin = pins[index] {
            result.append(pin)
            continue
        }
        guard span.columns <= columns else { return nil }
        var row = 0
        search: while true {
            if let rows, row + span.rows > rows { return nil }
            for column in stride(from: 0, through: columns - span.columns, by: span.columns > 1 ? 2 : 1) {
                let cell = Cell(column: column, row: row)
                if fits(cell, span) {
                    taken.formUnion(cells(cell, span))
                    result.append(cell)
                    break search
                }
            }
            row += 1
        }
    }
    return result
}
