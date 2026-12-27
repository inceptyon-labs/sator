import AppKit
import LayoutEngine
import Observation

/// A Home Screen being edited, with undo. Nothing reaches the phone until it's applied.
@MainActor
@Observable
final class Draft {
    let udid: String
    /// The layout editing started from.
    let base: Layout
    let baseDate: Date
    private(set) var layout: EditableLayout {
        didSet { hasChanges = differsFromStart }
    }
    /// Kept rather than worked out when asked: the window asks on every click.
    private(set) var hasChanges = false
    var selection: Set<Int> = []
    /// The folder shown open over the pages.
    private(set) var openFolder: Int?
    /// The entry the drag in progress started on, if it started on one.
    @ObservationIgnored private(set) var dragStart: Int?
    /// What the last drag started here carries, so a page can tell during the drag whether it
    /// has room. See `drag`.
    @ObservationIgnored private var dragging: DragPayload?
    /// Why the last edit didn't happen.
    var message: String? {
        didSet { messagePage = nil }
    }
    /// The page a refused drop was on, so the message shows there; nil shows it above the pages.
    var messagePage: Int?
    /// The item the arrow keys move from, and Space toggles. Shown with a ring after a key moves it.
    var cursor: Int?
    var showsCursor = false
    /// The page the arrow keys last went to, scrolled into view.
    var keyPage = 0
    /// When these changes were kept over a quit, until the next edit.
    private(set) var keptAt: Date?
    /// What a sort or lookup that takes a while is doing, while it runs.
    var busy: String?
    /// How much the apps a request put in To Delete are used, by bundle id, shown under them
    /// there. App use is private, so this isn't saved with the draft. Undo takes it back too.
    private(set) var useNotes: [String: String] = [:]

    @ObservationIgnored private let initial: EditableLayout
    /// Edits with the same key in a row make one undo step, as the keys of a folder name do.
    @ObservationIgnored private var coalescing: AnyHashable?
    private struct State: Equatable {
        let layout: EditableLayout
        let useNotes: [String: String]
    }
    private var state: State { State(layout: layout, useNotes: useNotes) }
    private var undoStack: [State] = []
    private var redoStack: [State] = []

    /// `saved` is a draft kept over a quit, edited from this same base.
    init(udid: String, base: Layout, baseDate: Date, pins: [[String: Int]], metrics: HomeScreenMetrics,
         saved: SavedDraft? = nil) {
        self.udid = udid
        self.base = base
        self.baseDate = baseDate
        let layout = EditableLayout(base, pins: pins, metrics: metrics)
        initial = layout
        self.layout = saved.map {
            EditableLayout($0.layout, pins: $0.pins, parked: $0.parked, toDelete: $0.toDelete, metrics: metrics)
        } ?? layout
        keptAt = saved?.kept
        hasChanges = differsFromStart
    }

    /// The draft as it stands, to keep over a quit.
    var saved: SavedDraft {
        let output = layout.output
        return SavedDraft(udid: udid, baseDate: baseDate, kept: .now, layout: output.layout, pins: output.pins,
                          parked: layout.parked.map(\.written), toDelete: layout.toDelete.map(\.written))
    }

    /// Goes up with every change, so work that waited (an icon load, a lookup) can tell the
    /// draft changed meanwhile.
    private(set) var revision = 0

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private var differsFromStart: Bool {
        let now = layout.output
        let then = initial.output
        // A draft kept from before an app update holds the older versions of its items.
        let moved = now.layout != then.layout && !now.layout.differsOnlyInAppVersions(from: then.layout)
        return moved || now.pins != then.pins || layout.toDelete != initial.toDelete
    }

    /// Makes an edit as one undo step, or part of the last one when it has the same
    /// `coalescing` key. A failed edit changes nothing and says why. `notes` go in `useNotes`.
    @discardableResult
    func edit(coalescing key: AnyHashable? = nil, notes: [String: String] = [:], _ change: (inout EditableLayout) throws -> Void) -> Bool {
        var copy = layout
        do {
            try change(&copy)
        } catch {
            message = "\(error)"
            return false
        }
        message = nil
        guard copy != layout else { return true }
        if key != nil, key == coalescing, undoStack.last?.layout == copy {
            // Back where the step began, as a name typed and then taken back: it changes nothing.
            undoStack.removeLast()
            coalescing = nil
        } else {
            if key == nil || key != coalescing {
                undoStack.append(state)
                redoStack.removeAll()
            }
            coalescing = key
        }
        layout = copy
        let deleting = Set(copy.toDelete.compactMap(\.appID))
        useNotes = useNotes.merging(notes) { $1 }.filter { deleting.contains($0.key) }
        revision += 1
        keptAt = nil
        tidySelection()
        return true
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(state)
        coalescing = nil
        layout = previous.layout
        useNotes = previous.useNotes
        revision += 1
        message = nil
        tidySelection()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        coalescing = nil
        layout = next.layout
        useNotes = next.useNotes
        revision += 1
        message = nil
        tidySelection()
    }

    /// Opens a folder over the pages, or closes it with nil. Its name is a new undo step each
    /// time it's opened.
    func open(folder id: Int?) {
        coalescing = nil
        openFolder = id
    }

    /// Renames a folder as its name is typed, trimmed. A blank name isn't kept, and neither is
    /// a change only to spaces around the name.
    func rename(folder: Int, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              layout.entry(folder)?.item.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) != name else { return }
        edit(coalescing: "rename \(folder)") { $0.rename(folder: folder, to: name) }
    }

    /// Click selects one item; with Command, adds or removes it.
    func select(_ id: Int, extending: Bool) {
        cursor = id
        showsCursor = false
        if case .page(let p, _)? = layout.spot(of: id) { keyPage = p }
        if extending {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
    }

    /// What a drag of this item carries: the selection when the item is in it.
    func dragged(_ id: Int) -> [Int] {
        selection.contains(id) ? orderedSelection : [id]
    }

    /// The payload of a drag starting on an entry. SwiftUI asks for it as the drag starts.
    func dragPayload(_ id: Int) -> String {
        dragStart = id
        dragging = .entries(dragged(id))
        return dragging!.string
    }

    /// What the drag in progress carries, when it started here. A drag from another app can
    /// follow one of ours, and nothing says when ours ended.
    var drag: DragPayload? {
        guard let dragging, NSPasteboard(name: .drag).string(forType: .string) == dragging.string else { return nil }
        return dragging
    }

    /// The payload of a drag of App Library apps.
    func dragPayload(library bundleIDs: [String]) -> String {
        dragStart = nil
        dragging = .library(bundleIDs)
        return dragging!.string
    }

    /// The payload of a drag of a page by its title.
    func dragPayload(page: Int) -> String {
        dragStart = nil
        dragging = .page(page)
        return dragging!.string
    }

    /// The selection in Home Screen order.
    var orderedSelection: [Int] {
        var out: [Int] = []
        for entry in layout.dock + layout.pages.flatMap(\.entries) + layout.parked + layout.toDelete {
            if selection.contains(entry.id) { out.append(entry.id) }
            out += entry.contents.map(\.id).filter(selection.contains)
        }
        return out
    }

    private func tidySelection() {
        selection = selection.filter { layout.entry($0) != nil }
        if let openFolder, layout.entry(openFolder)?.isFolder != true { self.openFolder = nil }
        keyPage = min(keyPage, max(0, layout.pages.count - 1))
    }
}

/// A draft kept over a quit: what it has become, and the snapshot it was edited from.
struct SavedDraft {
    let udid: String
    let baseDate: Date
    let kept: Date
    let layout: Layout
    let pins: [[String: Int]]
    let parked: [Item]
    let toDelete: [Item]

    private static let format = "com.inceptyon.sator.draft"
    static let url = URL.applicationSupportDirectory.appending(path: "Sator/Draft.plist")

    init(udid: String, baseDate: Date, kept: Date, layout: Layout, pins: [[String: Int]], parked: [Item], toDelete: [Item]) {
        self.udid = udid
        self.baseDate = baseDate
        self.kept = kept
        self.layout = layout
        self.pins = pins
        self.parked = parked
        self.toDelete = toDelete
    }

    init(data: Data) throws {
        let value = try PlistValue(propertyList: data)
        guard value["format"]?.string == Self.format, let udid = value["udid"]?.string, isValidUDID(udid),
              let baseDate = value["baseDate"]?.date, let kept = value["kept"]?.date, let state = value["iconState"],
              let pins = value["pins"]?.array, let parked = value["parked"]?.array else {
            throw LayoutError("not a saved draft")
        }
        self.init(udid: udid, baseDate: baseDate, kept: kept, layout: try Layout(iconState: state),
                  pins: pins.map { ($0.dict ?? [:]).compactMapValues { $0.int.map(Int.init) } },
                  parked: try parked.map(Item.init), toDelete: try (value["toDelete"]?.array ?? []).map(Item.init))
    }

    func data() throws -> Data {
        try PlistValue.dict([
            "format": .string(Self.format),
            "version": .int(1),
            "udid": .string(udid),
            "baseDate": .date(baseDate),
            "kept": .date(kept),
            "iconState": layout.iconState,
            "pins": .array(pins.map { .dict($0.mapValues { .int(Int64($0)) }) }),
            "parked": .array(parked.map(\.value)),
            "toDelete": .array(toDelete.map(\.value))
        ]).binaryData()
    }
}

/// What a drag carries, as text: entries of the draft, or apps from the App Library tray.
enum DragPayload {
    case entries([Int])
    case library([String])
    case page(Int)

    private static let entriesPrefix = "sator-entries:"
    private static let libraryPrefix = "sator-library:"
    private static let pagePrefix = "sator-page:"

    init?(_ string: String) {
        if string.hasPrefix(Self.entriesPrefix) {
            let ids = string.dropFirst(Self.entriesPrefix.count).split(separator: ",").compactMap { Int($0) }
            guard !ids.isEmpty else { return nil }
            self = .entries(ids)
        } else if string.hasPrefix(Self.libraryPrefix) {
            let ids = string.dropFirst(Self.libraryPrefix.count).split(separator: ",").map(String.init)
            guard !ids.isEmpty else { return nil }
            self = .library(ids)
        } else if string.hasPrefix(Self.pagePrefix), let page = Int(string.dropFirst(Self.pagePrefix.count)) {
            self = .page(page)
        } else {
            return nil
        }
    }

    var string: String {
        switch self {
        case .entries(let ids): Self.entriesPrefix + ids.map(String.init).joined(separator: ",")
        case .library(let ids): Self.libraryPrefix + ids.joined(separator: ",")
        case .page(let page): Self.pagePrefix + String(page)
        }
    }
}
