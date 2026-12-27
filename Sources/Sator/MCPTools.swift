import AppKit
import DeviceService
import Foundation
import LayoutEngine
import Store

/// What a tool sends back: text and images, or a problem to pass on.
struct ToolResult {
    var content: [JSON]
    var isError = false

    static func text(_ text: String) -> ToolResult {
        ToolResult(content: [["type": "text", "text": .string(text)]])
    }

    static func error(_ text: String) -> ToolResult {
        ToolResult(content: [["type": "text", "text": .string(text)]], isError: true)
    }

    var json: JSON { ["content": .array(content), "isError": .bool(isError)] }
}

/// Why a tool did nothing, worded to pass on to the user.
struct ToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

struct MCPTool {
    let name: String
    let title: String
    let description: String
    var properties: [String: JSON] = [:]
    var required: [String] = []
    var readOnly = false
    /// Leads to something that can't be undone, though only once the user confirms it.
    var destructive = false
    let run: @MainActor (AppModel, JSON) async throws -> ToolResult

    var definition: JSON {
        var schema: [String: JSON] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty { schema["required"] = .array(required.map(JSON.string)) }
        return ["name": .string(name), "title": .string(title), "description": .string(description),
                "inputSchema": .object(schema),
                "annotations": ["readOnlyHint": .bool(readOnly), "destructiveHint": .bool(destructive), "openWorldHint": false]]
    }
}

/// What the `arrange` tool can run.
enum ArrangePreset: String, CaseIterable {
    case fillPagesFromStart = "fill_pages_from_start"
    case makeCategoryFolders = "make_category_folders"
    case takeAppsOutOfEveryFolder = "take_apps_out_of_every_folder"
    case moveOffloadedToAppLibrary = "move_offloaded_to_app_library"
    case keepOnlyPage1 = "keep_only_page_1"

    /// What it does, for the tool's description. Two say it in their names.
    var help: String {
        switch self {
        case .fillPagesFromStart:
            "\(rawValue): every page's items from page 1 on, as many to a page as fit, closing gaps and empty pages."
        case .makeCategoryFolders:
            "\(rawValue): on each page, apps in folders by App Store category, two or more to a folder."
        case .takeAppsOutOfEveryFolder:
            "\(rawValue)."
        case .moveOffloadedToAppLibrary:
            "\(rawValue)."
        case .keepOnlyPage1:
            "\(rawValue): the apps on the other pages go to the App Library, and their widgets and web clips to Parking."
        }
    }

    /// Every preset's name, as "a, b or c".
    static var names: String {
        let names = allCases.map(\.rawValue)
        return names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1]
    }
}

/// The tools AI clients get. Edits go to the open draft as if made in the window, with Undo;
/// only the user can apply a draft to the phone.
@MainActor
enum MCPTools {
    static let instructions = """
        Sator arranges the Home Screen of the user's iPhone from this Mac. You work on a draft: \
        start_editing opens one from the latest read of the phone, and each edit shows in Sator's window \
        as it happens and can be undone there. Nothing reaches the phone until the user applies it: \
        review_changes opens the list of changes in Sator, and only the user can click Apply. \
        get_layout shows the pages, and edits name items by the ids it gives, which hold for the open draft. \
        Pages, rows and columns count from 1. Apps put in To Delete are deleted from the phone with their data \
        when the user applies, and only after the user confirms that in Sator.
        """

    private static let device: JSON = string("The device's name or UDID, from list_devices. Leave it out for the draft's device, or the only one.")

    static let all: [MCPTool] = [
        MCPTool(name: "list_devices", title: "List devices",
                description: "The iPhones and iPads Sator knows: connected or not, when each was last read, and which one has a draft open.",
                readOnly: true) { model, _ in MCPActions(model: model).mcpListDevices() },
        MCPTool(name: "get_layout", title: "Get the Home Screen",
                description: "The dock, pages, folders, Parking and To Delete of the open draft, or of a snapshot when no draft of that device is open. Each item has an id that edits use. Items set apart on a page, leaving gaps, show their row and column. Parking holds what's been taken off the pages: at Apply, apps left there go to the App Library and anything else is removed. To Delete holds apps to delete from the device at Apply.",
                properties: ["device": device,
                             "snapshot": integer("A snapshot from get_history to show instead, 1 being the latest read. Snapshots are read-only.")],
                readOnly: true) { model, arguments in try MCPActions(model: model).mcpGetLayout(arguments) },
        MCPTool(name: "get_app_library", title: "Get the App Library",
                description: "Installed apps that aren't on the Home Screen, in Parking or in To Delete. move_items adds them to the draft by bundle id. Needs the device connected unless its apps were read since Sator started.",
                properties: ["device": device], readOnly: true) { model, arguments in try await MCPActions(model: model).mcpAppLibrary(arguments) },
        MCPTool(name: "get_icons", title: "Get icons",
                description: "Icons as images, for judging color or what an app is. Up to 60 at a time, by item id from get_layout or by bundle id.",
                properties: ["device": device,
                             "ids": integers("Item ids from get_layout."),
                             "bundle_ids": strings("Bundle ids, such as App Library apps.")],
                readOnly: true) { model, arguments in try await MCPActions(model: model).mcpIcons(arguments) },
        MCPTool(name: "get_categories", title: "Get App Store categories",
                description: "Each app's App Store category, looked up online by bundle id and cached. Apple's own apps and apps the App Store doesn't list have none.",
                properties: ["bundle_ids": strings("Bundle ids.")], required: ["bundle_ids"],
                readOnly: true) { model, arguments in try await MCPActions(model: model).mcpCategories(arguments) },
        MCPTool(name: "get_history", title: "Get history",
                description: "Saved snapshots of a device's Home Screen, newest first, with what changed in each. Sator saves one whenever a read finds a change, and before and after every Apply.",
                properties: ["device": device, "limit": integer("How many, newest first. 10 if left out.")],
                readOnly: true) { model, arguments in try MCPActions(model: model).mcpHistory(arguments) },
        MCPTool(name: "read_device", title: "Read the device",
                description: "Reads the Home Screen from the device now and saves it as a snapshot if it changed. It doesn't change an open draft.",
                properties: ["device": device], readOnly: true) { model, arguments in try await MCPActions(model: model).mcpRead(arguments) },
        MCPTool(name: "start_editing", title: "Start editing",
                description: "Opens a draft of the device's latest snapshot, or says one is open already. Only one draft is open at a time, and the user may be editing it in the window too.",
                properties: ["device": device]) { model, arguments in try await MCPActions(model: model).mcpStartEditing(arguments) },
        MCPTool(name: "move_items", title: "Move items",
                description: "Moves items in the draft, or adds apps from the App Library. Destinations: page (the end of a page), new_page (a new page at that position), before or after an item, folder (into a folder), dock, parking (off the pages, to place later), or cell (set apart at a row and column on a page, leaving gaps). Apps and web clips can go in folders; folders and widgets can't.",
                properties: ["ids": integers("Item ids from get_layout."),
                             "app_library_apps": strings("Bundle ids from get_app_library, to add instead of ids."),
                             "to": string("Where they go.", values: ["page", "new_page", "before", "after", "folder", "dock", "parking", "cell"]),
                             "page": integer("For page, new_page and cell."),
                             "target": integer("The item id for before, after and folder."),
                             "row": integer("For cell."),
                             "column": integer("For cell.")],
                required: ["to"]) { model, arguments in try await MCPActions(model: model).mcpMove(arguments) },
        MCPTool(name: "move_to_app_library", title: "Move to the App Library",
                description: "Takes apps, or folders of only apps, off the Home Screen. They stay installed and go to the App Library at Apply.",
                properties: ["ids": integers("Item ids from get_layout.")], required: ["ids"]) { model, arguments in
                    try await MCPActions(model: model).mcpMoveToLibrary(arguments)
                },
        MCPTool(name: "delete_apps", title: "Delete apps",
                description: "Puts apps, or the apps in folders, in To Delete, by item id or App Library bundle id. When the user applies the draft, Sator asks them to confirm, then deletes these apps from the device with their data; nothing keeps a copy of that data. Apps that come with iOS can't be deleted here. move_items or move_to_app_library takes an app back out of To Delete.",
                properties: ["ids": integers("Item ids from get_layout."),
                             "app_library_apps": strings("Bundle ids from get_app_library, instead of ids.")],
                destructive: true) { model, arguments in try await MCPActions(model: model).mcpDeleteApps(arguments) },
        MCPTool(name: "make_folder", title: "Make a folder",
                description: "Puts apps and web clips in a new folder, where the first of them was.",
                properties: ["ids": integers("Item ids from get_layout."), "name": string("The folder's name.")],
                required: ["ids", "name"]) { model, arguments in try await MCPActions(model: model).mcpMakeFolder(arguments) },
        MCPTool(name: "rename_folder", title: "Rename a folder",
                description: "Renames a folder in the draft.",
                properties: ["id": integer("The folder's id."), "name": string("The new name.")],
                required: ["id", "name"]) { model, arguments in try await MCPActions(model: model).mcpRenameFolder(arguments) },
        MCPTool(name: "take_apart_folders", title: "Take folders apart",
                description: "Puts each folder's apps where the folder was. On a page, what no longer fits goes onto a new page after it; in the dock, to Parking.",
                properties: ["ids": integers("Folder ids.")], required: ["ids"]) { model, arguments in
                    try await MCPActions(model: model).mcpTakeApart(arguments)
                },
        MCPTool(name: "add_page", title: "Add a page",
                description: "Adds an empty page to the draft. A page left empty isn't written to the device.",
                properties: ["at": integer("Its position. After the last page if left out.")]) { model, arguments in
                    try await MCPActions(model: model).mcpAddPage(arguments)
                },
        MCPTool(name: "delete_page", title: "Delete a page",
                description: "Deletes a page from the draft. Its items go to Parking.",
                properties: ["page": integer("The page.")], required: ["page"]) { model, arguments in
                    try await MCPActions(model: model).mcpDeletePage(arguments)
                },
        MCPTool(name: "move_page", title: "Move a page",
                description: "Moves a page to another position.",
                properties: ["page": integer("The page."), "to": integer("Its new position.")],
                required: ["page", "to"]) { model, arguments in try await MCPActions(model: model).mcpMovePage(arguments) },
        MCPTool(name: "sort", title: "Sort",
                description: "Sorts by name, icon color or App Store category, then name. On pages, widgets and items set apart stay where they are. all_pages_as_one sorts every page's items as one run from page 1, filling each page; widgets stay on their pages.",
                properties: ["scope": string("What to sort.", values: ["page", "every_page", "all_pages_as_one", "folder", "dock", "parking"]),
                             "by": string("The order.", values: ["name", "color", "category"]),
                             "page": integer("For page."),
                             "folder": integer("The folder's id, for folder.")],
                required: ["scope", "by"]) { model, arguments in try await MCPActions(model: model).mcpSort(arguments) },
        MCPTool(name: "arrange", title: "Arrange",
                description: "Runs one of Sator's arrangements on the draft. " + ArrangePreset.allCases.map(\.help).joined(separator: " "),
                properties: ["preset": string("The arrangement.", values: ArrangePreset.allCases.map(\.rawValue)),
                             "pages": integers("For make_category_folders: the pages. Every page if left out.")],
                required: ["preset"]) { model, arguments in try await MCPActions(model: model).mcpArrange(arguments) },
        MCPTool(name: "undo", title: "Undo",
                description: "Undoes the last edit to the draft, whether it was made here or in the window.") { model, _ in
                    try await MCPActions(model: model).mcpUndo(redo: false)
                },
        MCPTool(name: "redo", title: "Redo", description: "Redoes the last edit undone.") { model, _ in
            try await MCPActions(model: model).mcpUndo(redo: true)
        },
        MCPTool(name: "discard_changes", title: "Discard the draft",
                description: "Closes the draft. When it has changes, Sator asks the user in its window first.") { model, _ in
                    try MCPActions(model: model).mcpDiscard()
                },
        MCPTool(name: "review_changes", title: "Review changes",
                description: "Reads the device, saves its layout as a backup, and opens the list of changes the draft makes in Sator's window. Returns the list. Only the user can apply it, in the window; get_apply_status says how that went.") { model, _ in
                    try await MCPActions(model: model).mcpReview()
                },
        MCPTool(name: "restore_snapshot", title: "Restore a snapshot",
                description: "Opens the list of changes that would put an earlier snapshot back on the device, in Sator's window. Only the user can apply it. Needs no draft open.",
                properties: ["device": device, "snapshot": integer("The snapshot from get_history; 1 is the latest.")],
                required: ["snapshot"]) { model, arguments in try await MCPActions(model: model).mcpRestore(arguments) },
        MCPTool(name: "get_apply_status", title: "Get Apply status",
                description: "Whether a list of changes is open in Sator, being applied, or done, and how it went.",
                readOnly: true) { model, _ in MCPActions(model: model).mcpApplyStatus() },
    ]

    private static func string(_ description: String, values: [String]? = nil) -> JSON {
        var schema: [String: JSON] = ["type": "string", "description": .string(description)]
        if let values { schema["enum"] = .array(values.map(JSON.string)) }
        return .object(schema)
    }

    private static func integer(_ description: String) -> JSON {
        ["type": "integer", "description": .string(description)]
    }

    private static func integers(_ description: String) -> JSON {
        ["type": "array", "items": ["type": "integer"], "description": .string(description)]
    }

    private static func strings(_ description: String) -> JSON {
        ["type": "array", "items": ["type": "string"], "description": .string(description)]
    }
}

// MARK: - reading

/// Runs the tools on the app's model, through the functions the window uses.
@MainActor
struct MCPActions {
    let model: AppModel

    fileprivate func mcpListDevices() -> ToolResult {
        let rows: [JSON] = model.deviceEntries.map { entry in
            var row: [String: JSON] = ["name": .string(entry.name), "udid": .string(entry.udid),
                                       "connected": .bool(entry.info != nil), "editable": .bool(model.knowsGrid(entry.udid))]
            if let info = entry.info { row["via"] = .string(info.transports.map(\.description).joined(separator: ", ")) }
            if case .done(_, _, let date, _) = model.reads[entry.udid] { row["lastRead"] = .string(Self.mcpDate(date)) }
            if let snapshots = model.layouts.history[entry.udid], let latest = snapshots.first {
                // A read that finds the layout unchanged saves no snapshot, so this can be older.
                row["latestSnapshot"] = .string(Self.mcpDate(latest.date))
                row["snapshots"] = .int(snapshots.count)
            }
            if case .failed(let message) = model.reads[entry.udid] { row["readProblem"] = .string(message) }
            if let draft = model.draft, draft.udid == entry.udid {
                row["draft"] = draft.hasChanges ? "open, with changes" : "open, unchanged"
            }
            return .object(row)
        }
        return .text(JSON.array(rows).text)
    }

    fileprivate func mcpGetLayout(_ arguments: JSON) throws -> ToolResult {
        let udid = try mcpDevice(arguments)
        let number = arguments["snapshot"]?.int
        var out: [String: JSON] = ["device": .string(model.name(of: udid))]
        let layout: EditableLayout
        let base: Layout
        let names: [String: String]
        if number == nil, let draft = model.draft, draft.udid == udid {
            layout = draft.layout
            base = draft.base
            names = model.appNames(draft)
            out["showing"] = .string("The draft, edited from the read of \(Self.mcpDate(draft.baseDate))")
            out["hasChanges"] = .bool(draft.hasChanges)
        } else {
            let snapshot = try mcpSnapshot(udid, number)
            guard let read = model.layouts.layout(of: snapshot) else { throw ToolError("That snapshot can't be opened.") }
            layout = EditableLayout(read, pins: model.layouts.pins(of: snapshot), metrics: model.assets.metrics[udid] ?? .phone)
            base = read
            var known = read.appNames
            for app in model.installed[udid] ?? [] where known[app.bundleID] == nil { known[app.bundleID] = app.name }
            names = known
            let ids = if let draft = model.draft, draft.udid == udid {
                "Edit with the ids from get_layout without a snapshot: the draft's can differ."
            } else if number ?? 1 == 1 {
                "start_editing opens a draft of it, with the same ids."
            } else {
                "Its ids aren't a draft's: start_editing opens a draft of the latest snapshot, so call get_layout again after it."
            }
            out["showing"] = .string("Snapshot \(number ?? 1), from \(Self.mcpDate(snapshot.date)) (\(snapshot.source)). It's read-only. \(ids)")
        }
        let metrics = layout.metrics
        out["grid"] = ["columns": .int(metrics.columns), "rows": .int(metrics.rows), "dockSize": .int(metrics.dockCount),
                       "maxPages": .int(metrics.maxPages), "folderPageSize": .int(metrics.folderPageSize)]
        func item(_ entry: EditableLayout.Entry, pin: Cell?) -> JSON {
            var object: [String: JSON] = ["id": .int(entry.id), "name": .string(base.title(of: entry.written, appNames: names))]
            if entry.isFolder {
                object["type"] = "folder"
                object["items"] = .array(entry.contents.map { item($0, pin: nil) })
            } else {
                switch entry.item.kind {
                case .app(let id):
                    object["type"] = "app"
                    object["bundleID"] = .string(id)
                case .offloadedApp(let id):
                    object["type"] = "app"
                    object["bundleID"] = .string(id)
                    object["offloaded"] = true
                case .webClip:
                    object["type"] = "webClip"
                case .widget(_, let size):
                    object["type"] = "widget"
                    object["size"] = .string(size ?? "small")
                case .folder, .unknown:
                    object["type"] = "other"
                }
            }
            if let pin { object["setApart"] = ["row": .int(pin.row + 1), "column": .int(pin.column + 1)] }
            return .object(object)
        }
        out["dock"] = .array(layout.dock.map { item($0, pin: nil) })
        out["pages"] = .array(layout.pages.enumerated().map { index, page in
            ["page": .int(index + 1), "items": .array(page.entries.map { item($0, pin: page.pins[$0.id]) })]
        })
        out["parking"] = .array(layout.parked.map { item($0, pin: nil) })
        out["toDelete"] = .array(layout.toDelete.map { item($0, pin: nil) })
        return .text(JSON.object(out).text)
    }

    fileprivate func mcpAppLibrary(_ arguments: JSON) async throws -> ToolResult {
        let udid = try mcpDevice(arguments)
        let apps = try await mcpInstalled(udid)
        let placed: Set<String>
        if let draft = model.draft, draft.udid == udid {
            placed = draft.layout.appIDs
        } else {
            guard let snapshot = model.layouts.history[udid]?.first, let layout = model.layouts.layout(of: snapshot) else {
                throw ToolError("\(model.name(of: udid)) hasn't been read yet. Call read_device.")
            }
            placed = layout.visibleAppIDs
        }
        let library = apps.filter { $0.isShownInLibrary && !placed.contains($0.bundleID) }
            .sorted { ($0.name ?? $0.bundleID).localizedStandardCompare($1.name ?? $1.bundleID) == .orderedAscending }
        let rows: [JSON] = library.map { app in
            var row: [String: JSON] = ["name": .string(app.name ?? app.bundleID), "bundleID": .string(app.bundleID)]
            if app.isOffloaded { row["offloaded"] = true }
            return .object(row)
        }
        return .text(JSON.array(rows).text)
    }

    fileprivate func mcpIcons(_ arguments: JSON) async throws -> ToolResult {
        let udid = try mcpDevice(arguments)
        let ids = arguments["ids"]?.array?.compactMap(\.int) ?? []
        let bundleIDs = arguments["bundle_ids"]?.array?.compactMap(\.string) ?? []
        guard !ids.isEmpty || !bundleIDs.isEmpty else { throw ToolError("Give ids or bundle_ids.") }
        guard ids.count + bundleIDs.count <= 60 else { throw ToolError("Ask for 60 icons or fewer at a time.") }
        let fetch = model.isConnected(udid)
        let requests = try mcpIconRequests(ids, udid: udid) + bundleIDs.map { (label: $0, id: $0, modified: nil) }
        var content: [JSON] = []
        for request in requests { content += await mcpIcon(request, udid: udid, fetch: fetch) }
        return ToolResult(content: content)
    }

    /// An icon to get, or with no id, only the label, which says why there's none.
    private typealias IconRequest = (label: String, id: String?, modified: Date?)

    /// The icons of items in the open draft, or in the latest snapshot when no draft of the device is open.
    private func mcpIconRequests(_ ids: [Int], udid: String) throws -> [IconRequest] {
        guard !ids.isEmpty else { return [] }
        let layout: EditableLayout
        if let draft = model.draft, draft.udid == udid {
            layout = draft.layout
        } else {
            let snapshot = try mcpSnapshot(udid, nil)
            guard let read = model.layouts.layout(of: snapshot) else { throw ToolError("The latest snapshot can't be opened.") }
            layout = EditableLayout(read, pins: model.layouts.pins(of: snapshot), metrics: model.assets.metrics[udid] ?? .phone)
        }
        return ids.map { id in
            guard let entry = layout.entry(id) else { return ("Item \(id): not in the layout", nil, nil) }
            if entry.isFolder || entry.isWidget {
                return ("Item \(id): \(entry.isFolder ? "a folder" : "a widget") has no icon of its own", nil, nil)
            }
            return ("Item \(id)", entry.appID ?? entry.item.raw["displayIdentifier"]?.string,
                    entry.item.raw["iconModDate"]?.date)
        }
    }

    private func mcpIcon(_ request: IconRequest, udid: String, fetch: Bool) async -> [JSON] {
        guard let id = request.id else { return [["type": "text", "text": .string(request.label)]] }
        guard let image = await model.assets.icon(udid, id: id, modified: request.modified, fetch: fetch),
              let png = Self.mcpPNG(image, size: 64) else {
            return [["type": "text", "text": .string("\(request.label): no icon\(fetch ? "" : " cached; connect the device")")]]
        }
        return [["type": "text", "text": .string(request.label)],
                ["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"]]
    }

    fileprivate func mcpCategories(_ arguments: JSON) async throws -> ToolResult {
        let ids = arguments["bundle_ids"]?.array?.compactMap(\.string) ?? []
        guard !ids.isEmpty else { throw ToolError("Give bundle_ids.") }
        let found = await model.categories.categories(for: ids)
        guard ids.allSatisfy(model.categories.isKnown) else { throw ToolError(CategoryStore.unreachable) }
        return .text(JSON.object(Dictionary(ids.map { ($0, found[$0].map(JSON.string) ?? .null) }) { first, _ in first }).text)
    }

    fileprivate func mcpHistory(_ arguments: JSON) throws -> ToolResult {
        let udid = try mcpDevice(arguments)
        let limit = min(max(arguments["limit"]?.int ?? 10, 1), 50)
        let rows: [JSON] = (model.layouts.history[udid] ?? []).prefix(limit).enumerated().map { index, snapshot in
            var row: [String: JSON] = ["snapshot": .int(index + 1), "date": .string(Self.mcpDate(snapshot.date)),
                                       "source": .string(snapshot.source)]
            if let layout = model.layouts.layout(of: snapshot) { row["contents"] = .string(layout.summary.words) }
            if let diff = model.layouts.diff(for: snapshot) {
                let lines = changeGroups(diff).flatMap { group in group.lines.map { "\(group.title): \($0.text)" } }
                    + model.layouts.gapChanges(for: snapshot).map { "Gaps: \($0)" }
                row["changes"] = lines.isEmpty ? "Nothing was added, removed, moved or renamed, and no gaps changed."
                    : .array(lines.prefix(25).map(JSON.string) + (lines.count > 25 ? [.string("and \(lines.count - 25) more")] : []))
            } else {
                row["changes"] = "The first snapshot of this device."
            }
            return .object(row)
        }
        return .text(JSON.array(rows).text)
    }

    fileprivate func mcpRead(_ arguments: JSON) async throws -> ToolResult {
        let udid = try mcpDevice(arguments)
        guard model.isConnected(udid) else {
            throw ToolError("\(model.name(of: udid)) isn't connected. Connect it with a cable or bring it onto the same Wi-Fi as this Mac.")
        }
        model.read(udid)
        let deadline = Date.now.addingTimeInterval(90)
        while model.isReading(udid), Date.now < deadline { try? await Task.sleep(for: .milliseconds(250)) }
        switch model.reads[udid] {
        case .done(let summary, let transport, _, _)?:
            var text = "Read \(model.name(of: udid)) over \(transport.description): \(summary.words)."
            if let draft = model.draft, draft.udid == udid {
                text += " The open draft is unchanged; review_changes compares it with the device as it is then."
            }
            return .text(text)
        case .failed(let message)?:
            throw ToolError(message)
        case .reading?, nil:
            throw ToolError("The read is taking a long time. Try again in a moment.")
        }
    }
}

// MARK: - editing

extension MCPActions {
    fileprivate func mcpStartEditing(_ arguments: JSON) async throws -> ToolResult {
        let udid = try mcpDevice(arguments)
        if let draft = model.draft {
            guard draft.udid == udid else {
                throw ToolError("A draft of \(model.name(of: draft.udid)) is open. It has to be applied or discarded first.")
            }
            return .text("A draft of \(model.name(of: udid)) is open already\(draft.hasChanges ? ", with changes" : ""). \(mcpSummary(draft))")
        }
        let snapshot = try mcpSnapshot(udid, nil)
        // The grid comes from the cache, which may still be loading just after launch.
        await model.assets.load(udid)
        guard model.knowsGrid(udid) else { throw ToolError("Sator doesn't know the size of this device's grid yet. Connect it, then call read_device.") }
        guard model.layouts.canWrite(snapshot) else {
            throw ToolError("The latest snapshot is an imported file that doesn't say which device it's from, so it can't be edited.")
        }
        guard model.draft == nil else { throw ToolError("A draft was opened meanwhile. Call start_editing again.") }
        model.startEditing(snapshot)
        guard let draft = model.draft else { throw ToolError("The draft couldn't be opened.") }
        model.select(snapshot.persistentModelID)
        return .text("Opened a draft of the Home Screen of \(model.name(of: udid)), as read at \(Self.mcpDate(snapshot.date)). \(mcpSummary(draft))")
    }

    fileprivate func mcpMove(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let ids = arguments["ids"]?.array?.compactMap(\.int) ?? []
        let apps = arguments["app_library_apps"]?.array?.compactMap(\.string) ?? []
        guard ids.isEmpty != apps.isEmpty else { throw ToolError("Give either ids or app_library_apps.") }
        if apps.isEmpty {
            try mcpCheck(ids, in: draft)
            let target = try mcpTarget(arguments, draft: draft)
            return await mcpEdit(draft, done: "Moved \(Self.count(ids.count, "item")).") {
                draft.edit { try $0.move(ids, to: target) }
            }
        }
        _ = try await mcpInstalled(draft.udid)
        guard draft === model.draft, model.applying == nil else { throw ToolError("The draft closed meanwhile.") }
        let library = Set((model.libraryApps(draft) ?? []).map(\.bundleID))
        let missing = apps.filter { !library.contains($0) }
        guard missing.isEmpty else {
            throw ToolError("Not in the App Library: \(missing.joined(separator: ", ")). get_app_library lists what is.")
        }
        let target = try mcpTarget(arguments, draft: draft)
        let items = model.libraryItems(apps, draft: draft)
        return await mcpEdit(draft, done: "Added \(Self.count(apps.count, "app")) from the App Library.") {
            draft.edit { _ = try $0.add(items, to: target) }
        }
    }

    fileprivate func mcpMoveToLibrary(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let ids = arguments["ids"]?.array?.compactMap(\.int) ?? []
        try mcpCheck(ids, in: draft)
        return await mcpEdit(draft, done: "Took \(Self.count(ids.count, "item")) off the Home Screen; the apps go to the App Library at Apply.") {
            model.moveToLibrary(ids, draft: draft)
        }
    }

    fileprivate func mcpDeleteApps(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let ids = arguments["ids"]?.array?.compactMap(\.int) ?? []
        let apps = arguments["app_library_apps"]?.array?.compactMap(\.string) ?? []
        guard ids.isEmpty != apps.isEmpty else { throw ToolError("Give either ids or app_library_apps.") }
        func done(_ names: [String]) -> String {
            "Put \(listed(names)) in To Delete. When the user applies, Sator asks them to confirm, then deletes them from the device."
        }
        if apps.isEmpty {
            try mcpCheck(ids, in: draft)
            let names = ids.compactMap(draft.layout.entry).flatMap { $0.isFolder ? $0.contents : [$0] }.map { model.title($0, in: draft) }
            return await mcpEdit(draft, done: done(names)) { model.deleteApps(ids, draft: draft) }
        }
        _ = try await mcpInstalled(draft.udid)
        guard draft === model.draft, model.applying == nil else { throw ToolError("The draft closed meanwhile.") }
        let library = Set((model.libraryApps(draft) ?? []).map(\.bundleID))
        let missing = apps.filter { !library.contains($0) }
        guard missing.isEmpty else {
            throw ToolError("Not in the App Library: \(missing.joined(separator: ", ")). get_app_library lists what is.")
        }
        let names = Dictionary((model.installed[draft.udid] ?? []).map { ($0.bundleID, $0.name ?? $0.bundleID) }) { a, _ in a }
        return await mcpEdit(draft, done: done(apps.map { names[$0] ?? $0 })) { model.deleteLibraryApps(apps, draft: draft) }
    }

    fileprivate func mcpMakeFolder(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let ids = arguments["ids"]?.array?.compactMap(\.int) ?? []
        let name = (arguments["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolError("Give the folder a name.") }
        try mcpCheck(ids, in: draft)
        var folder = 0
        return await mcpEdit(draft, done: "Made the folder \(name), id \(folder).") {
            draft.edit { folder = try $0.makeFolder(named: name, from: ids) }
        }
    }

    fileprivate func mcpRenameFolder(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        guard let id = arguments["id"]?.int, draft.layout.entry(id)?.isFolder == true else {
            throw ToolError("Give id: a folder's id from get_layout.")
        }
        let name = (arguments["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolError("Give the folder a name.") }
        // Not draft.rename, which joins a name's keystrokes into one undo step.
        return await mcpEdit(draft, done: "Renamed it \(name).") { draft.edit { $0.rename(folder: id, to: name) } }
    }

    fileprivate func mcpTakeApart(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let ids = arguments["ids"]?.array?.compactMap(\.int) ?? []
        try mcpCheck(ids, in: draft)
        guard ids.allSatisfy({ draft.layout.entry($0)?.isFolder == true }) else { throw ToolError("Only folders can be taken apart.") }
        return await mcpEdit(draft, done: "Took apart \(Self.count(ids.count, "folder")).") { model.takeApart(ids, draft: draft) }
    }

    fileprivate func mcpAddPage(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let count = draft.layout.pages.count
        let at = arguments["at"]?.int ?? count + 1
        guard (1...count + 1).contains(at) else { throw ToolError("A new page can go at 1 to \(count + 1).") }
        return await mcpEdit(draft, done: "Added page \(at).") { draft.edit { try $0.addPage(at: at - 1) } }
    }

    fileprivate func mcpDeletePage(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let page = try mcpPage(arguments["page"], draft: draft)
        let empty = draft.layout.pages[page].entries.isEmpty
        return await mcpEdit(draft, done: "Deleted page \(page + 1)\(empty ? "" : "; its items went to Parking").") {
            draft.edit { $0.removePage(page) }
        }
    }

    fileprivate func mcpMovePage(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let page = try mcpPage(arguments["page"], draft: draft)
        let to = try mcpPage(arguments["to"], draft: draft)
        return await mcpEdit(draft, done: "Moved page \(page + 1) to \(to + 1).") { draft.edit { $0.movePage(page, to: to) } }
    }

    fileprivate func mcpSort(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        let order: ArrangeOrder
        switch arguments["by"]?.string {
        case "name": order = .name
        case "color": order = .color
        case "category": order = .category
        default: throw ToolError("Give by: name, color or category.")
        }
        let scope = arguments["scope"]?.string ?? ""
        let containers: [EditableLayout.Container]
        switch scope {
        case "all_pages_as_one":
            return await mcpEdit(draft, done: "Sorted all pages as one.") { await model.sortAcrossPages(by: order, draft: draft) }
        case "every_page": containers = draft.layout.pages.indices.map { .page($0) }
        case "page": containers = [.page(try mcpPage(arguments["page"], draft: draft))]
        case "folder":
            guard let id = arguments["folder"]?.int, draft.layout.entry(id)?.isFolder == true else {
                throw ToolError("Give folder: a folder's id from get_layout.")
            }
            containers = [.folder(id, page: nil)]
        case "dock": containers = [.dock]
        case "parking": containers = [.parked]
        default: throw ToolError("Give scope: page, every_page, all_pages_as_one, folder, dock or parking.")
        }
        return await mcpEdit(draft, done: "Sorted.") { await model.arrange(containers, by: order, draft: draft) }
    }

    fileprivate func mcpArrange(_ arguments: JSON) async throws -> ToolResult {
        let draft = try mcpDraft()
        guard let preset = arguments["preset"]?.string.flatMap(ArrangePreset.init) else {
            throw ToolError("Give preset: \(ArrangePreset.names).")
        }
        switch preset {
        case .fillPagesFromStart:
            return await mcpEdit(draft, done: "Filled the pages from the start.") { model.fillFromStart(draft: draft) }
        case .makeCategoryFolders:
            var pages = Array(draft.layout.pages.indices)
            if let value = arguments["pages"], value != .null {
                guard let list = value.array else { throw ToolError("Give pages as a list of page numbers, like [1, 2].") }
                pages = try list.map { try mcpPage($0, draft: draft) }
            }
            return await mcpEdit(draft, done: "Made folders by App Store category.") {
                await model.makeCategoryFolders(pages: pages, draft: draft)
            }
        case .takeAppsOutOfEveryFolder:
            let folders = model.folders(on: Array(draft.layout.pages.indices), draft: draft)
            guard !folders.isEmpty else { throw ToolError("There are no folders on the pages.") }
            return await mcpEdit(draft, done: "Took apart \(Self.count(folders.count, "folder")).") { model.takeApart(folders, draft: draft) }
        case .moveOffloadedToAppLibrary:
            return await mcpEdit(draft, done: "Took the offloaded apps off the Home Screen; they go to the App Library at Apply.") {
                model.moveOffloadedToLibrary(draft: draft)
            }
        case .keepOnlyPage1:
            return await mcpEdit(draft, done: "Kept only page 1.") { model.keepFirstPageOnly(draft: draft) }
        }
    }

    fileprivate func mcpUndo(redo: Bool) async throws -> ToolResult {
        let draft = try mcpDraft()
        if redo {
            guard draft.canRedo else { throw ToolError("Nothing to redo.") }
            draft.redo()
            return .text("Redid the last edit undone. \(mcpSummary(draft))")
        }
        guard draft.canUndo else { throw ToolError("Nothing to undo.") }
        draft.undo()
        return .text("Undid the last edit. \(mcpSummary(draft))")
    }

    fileprivate func mcpDiscard() throws -> ToolResult {
        guard let draft = model.draft else { throw ToolError("No draft is open.") }
        guard model.applying == nil else { throw ToolError("The list of changes is open in Sator. The user has to close it first.") }
        guard draft.hasChanges else {
            model.discardDraft()
            return .text("Closed the draft; it had no changes.")
        }
        model.confirmingDiscard = true
        model.opensWindow = true
        return .text("Sator is asking the user in its window whether to discard the changes.")
    }
}

// MARK: - applying

extension MCPActions {
    fileprivate func mcpReview() async throws -> ToolResult {
        guard let draft = model.draft else { throw ToolError("No draft is open.") }
        if model.applying != nil { return mcpApplyStatus() }
        guard draft.hasChanges else { throw ToolError("The draft has no changes to apply.") }
        guard model.isConnected(draft.udid) else {
            throw ToolError("\(model.name(of: draft.udid)) isn't connected. Connect it with a cable or bring it onto the same Wi-Fi as this Mac.")
        }
        if let busy = draft.busy { throw ToolError("Sator is still busy: \(busy)") }
        model.reviewDraft()
        model.opensWindow = true
        return try await mcpAwaitPlan()
    }

    fileprivate func mcpRestore(_ arguments: JSON) async throws -> ToolResult {
        let udid = try mcpDevice(arguments)
        guard let number = arguments["snapshot"]?.int else { throw ToolError("Give snapshot: its number from get_history.") }
        let snapshot = try mcpSnapshot(udid, number)
        guard model.draft == nil else { throw ToolError("A draft is open. It has to be applied or discarded first.") }
        guard model.applying == nil else { throw ToolError("A list of changes is open in Sator already.") }
        guard model.isConnected(udid) else {
            throw ToolError("\(model.name(of: udid)) isn't connected. Connect it with a cable or bring it onto the same Wi-Fi as this Mac.")
        }
        guard !model.layouts.isLatestRead(snapshot) else { throw ToolError("That's the layout the device was last read with.") }
        guard model.canRestore(snapshot) else { throw ToolError("This snapshot can't be written to the device.") }
        model.reviewRestore(snapshot)
        model.opensWindow = true
        return try await mcpAwaitPlan()
    }

    /// Waits for the list of changes, then describes it.
    private func mcpAwaitPlan() async throws -> ToolResult {
        guard let session = model.applying else { return mcpApplyStatus() }
        let deadline = Date.now.addingTimeInterval(120)
        while case .preparing = session.phase, model.applying === session, Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard model.applying === session else { return .text("The user closed the list of changes.") }
        switch session.phase {
        case .ready(let plan):
            let license = plan.isEmpty || model.canApply(session) ? "" : "\nThat needs a Sator license, which the user can buy or enter there."
            return .text(mcpDescribe(plan, restore: session.isRestore) + license)
        case .failed(let problem):
            throw ToolError(problem.message)
        case .preparing, .applying, .done:
            return mcpApplyStatus()
        }
    }

    private func mcpDescribe(_ plan: ApplyPlan, restore: Bool) -> String {
        guard !plan.isEmpty else {
            return "Nothing to change: the device already shows this layout. The user can close the list in Sator."
        }
        var lines = ["The list of changes is open in Sator's window. Only the user can \(restore ? "restore" : "apply") it there; Sator saves the device's current layout first."]
        if !plan.deleting.isEmpty {
            lines.append("Delete from the device, with their data, once the user confirms that too: \(plan.deleting.map(\.name).joined(separator: ", ")).")
        }
        if plan.phoneChanged {
            lines.append("The Home Screen changed on the device after editing started, so this list also undoes those changes.")
        }
        if !plan.leftOut.isEmpty {
            lines.append("Left out, since they aren't on the device anymore: \(plan.leftOut.joined(separator: ", ")).")
        }
        for group in changeGroups(plan.diff, planned: true, deleting: Set(plan.deleting.map(\.bundleID))) {
            lines.append("\(group.title):")
            lines += group.lines.map { "- \($0.text)" }
        }
        if !plan.pinChanges.isEmpty {
            lines.append("Gaps:")
            lines += plan.pinChanges.map { "- \($0)" }
        }
        if plan.writesLayout {
            lines.append("If a Focus shows chosen Home Screen pages, the user has to choose them again on the device afterwards.")
        }
        if plan.movesWidgets { lines.append("Widgets that moved or changed size can lose their settings and may need setting up again.") }
        return lines.joined(separator: "\n")
    }

    fileprivate func mcpApplyStatus() -> ToolResult {
        guard let session = model.applying else { return .text("No list of changes is open in Sator.") }
        let what = session.isRestore ? "Restore" : "Apply"
        switch session.phase {
        case .preparing:
            return .text("Sator is reading the device to make the list of changes.")
        case .ready:
            return .text("The list of changes is open in Sator, waiting for the user to \(what.lowercased()) it or cancel.")
        case .applying(let plan):
            return .text(session.step != nil || !plan.writesLayout ? "Sator is deleting the apps in To Delete from the device."
                                                                     : "Sator is writing the layout to the device.")
        case .done(let result, let pinned, let warning, let deletions):
            let lines = [result.map { mcpDescribe($0.outcome, pinned: pinned, what: what) }, warning].compactMap { $0 }
            return .text((lines + mcpDescribe(deletions)).joined(separator: " "))
        case .failed(let problem):
            return .text("\(what) failed: \(problem.message)")
        }
    }

    private func mcpDescribe(_ outcome: ApplyResult.Outcome, pinned: Bool, what: String) -> String {
        switch outcome {
        case .verified where pinned:
            "\(what) finished: the device read back as sent. Gaps can't be read back, so the user should check that the items set apart are in their spots."
        case .verified: "\(what) finished: the device read back as sent."
        case .rolledBack: "The device didn't read back as sent, so Sator put the layout from before back."
        case .rollbackFailed: "The device didn't read back as sent, and putting the layout from before back didn't work either. The user should check the device."
        }
    }

    private func mcpDescribe(_ deletions: [Deletion]) -> [String] {
        var lines: [String] = []
        let deleted = deletions.filter { $0.failure == nil }.map(\.name)
        if !deleted.isEmpty { lines.append("Deleted from the device: \(deleted.joined(separator: ", ")).") }
        for failure in deletions.failures {
            lines.append("\(listed(failure.names)) \(failure.names.count == 1 ? "wasn't" : "weren't") deleted: \(failure.reason)")
        }
        if !deletions.failures.isEmpty { lines.append("Apps that weren't deleted are still in To Delete.") }
        return lines
    }
}

// MARK: - helpers

extension MCPActions {
    /// The device a tool names, or the one it must mean.
    private func mcpDevice(_ arguments: JSON) throws -> String {
        let entries = model.deviceEntries
        if let asked = arguments["device"]?.string, !asked.isEmpty {
            // Phones name themselves with a curly apostrophe; people type a straight one.
            func plain(_ name: String) -> String { name.replacingOccurrences(of: "\u{2019}", with: "'").lowercased() }
            if let entry = entries.first(where: { $0.udid == asked }) { return entry.udid }
            let named = entries.filter { plain($0.name) == plain(asked) }
            guard !named.isEmpty else {
                throw ToolError("No device called \(asked). Sator knows: \(entries.map(\.name).joined(separator: ", ")).")
            }
            guard named.count == 1 else {
                throw ToolError("\(named.count) devices are called \(asked). Give the udid from list_devices instead.")
            }
            return named[0].udid
        }
        if let draft = model.draft { return draft.udid }
        let connected = entries.filter { $0.info != nil }
        if connected.count == 1 { return connected[0].udid }
        if entries.count == 1 { return entries[0].udid }
        guard !entries.isEmpty else { throw ToolError("Sator doesn't know a device yet. Connect the iPhone with a cable.") }
        throw ToolError("Say which device: \(entries.map(\.name).joined(separator: ", ")).")
    }

    /// A snapshot by its number in get_history, 1 being the latest.
    private func mcpSnapshot(_ udid: String, _ number: Int?) throws -> Snapshot {
        guard let list = model.layouts.history[udid], !list.isEmpty else {
            throw ToolError("\(model.name(of: udid)) hasn't been read yet. Call read_device.")
        }
        let number = number ?? 1
        guard (1...list.count).contains(number) else {
            throw ToolError("\(model.name(of: udid)) has \(Self.count(list.count, "snapshot")); there's no snapshot \(number).")
        }
        return list[number - 1]
    }

    /// The open draft, when it can be edited now.
    private func mcpDraft() throws -> Draft {
        guard let draft = model.draft else { throw ToolError("No draft is open. Call start_editing first.") }
        guard model.applying == nil else { throw ToolError("The list of changes is open in Sator. The user has to close it before the draft can change.") }
        if let busy = draft.busy { throw ToolError("Sator is still busy: \(busy)") }
        return draft
    }

    private func mcpCheck(_ ids: [Int], in draft: Draft) throws {
        guard !ids.isEmpty else { throw ToolError("Give ids: item ids from get_layout.") }
        let unknown = ids.filter { draft.layout.entry($0) == nil }
        guard unknown.isEmpty else {
            throw ToolError("The draft has no item \(unknown.map(String.init).joined(separator: ", ")). Call get_layout for the current ids.")
        }
    }

    /// A page number from 1, as an index.
    private func mcpPage(_ value: JSON?, draft: Draft) throws -> Int {
        let count = draft.layout.pages.count
        guard let page = value?.int else { throw ToolError("Say which page, 1 to \(count).") }
        guard page >= 1, page <= count else {
            throw ToolError("The draft has \(Self.count(count, "page")); there's no page \(page).")
        }
        return page - 1
    }

    private func mcpTarget(_ arguments: JSON, draft: Draft) throws -> EditableLayout.Target {
        let layout = draft.layout
        func anchor() throws -> Int {
            guard let id = arguments["target"]?.int, layout.entry(id) != nil else {
                throw ToolError("Give target: the id of an item in the draft.")
            }
            return id
        }
        switch arguments["to"]?.string {
        case "page":
            return .end(.page(try mcpPage(arguments["page"], draft: draft)))
        case "new_page":
            let at = arguments["page"]?.int ?? layout.pages.count + 1
            guard (1...layout.pages.count + 1).contains(at) else {
                throw ToolError("A new page can go at 1 to \(layout.pages.count + 1).")
            }
            return .newPage(at - 1)
        case "before":
            return .before(try anchor())
        case "after":
            return .after(try anchor())
        case "folder":
            let id = try anchor()
            guard layout.entry(id)?.isFolder == true else { throw ToolError("Item \(id) isn't a folder.") }
            return .end(.folder(id, page: nil))
        case "dock":
            return .end(.dock)
        case "parking":
            return .end(.parked)
        case "cell":
            return .cell(page: try mcpPage(arguments["page"], draft: draft), try mcpCell(arguments, metrics: layout.metrics))
        default:
            throw ToolError("Give to: page, new_page, before, after, folder, dock, parking or cell.")
        }
    }

    private func mcpCell(_ arguments: JSON, metrics: HomeScreenMetrics) throws -> Cell {
        let rows = metrics.rows, columns = metrics.columns
        guard let row = arguments["row"]?.int, let column = arguments["column"]?.int,
              (1...rows).contains(row), (1...columns).contains(column) else {
            throw ToolError("Give row 1 to \(rows) and column 1 to \(columns).")
        }
        return Cell(column: column - 1, row: row - 1)
    }

    /// Makes an edit through the same code as the window and says how it went: what Sator said
    /// about it, and the pages after. An edit that changed nothing is an error when Sator said why.
    private func mcpEdit(_ draft: Draft, done: @autoclosure () -> String, _ change: () async -> Void) async -> ToolResult {
        let before = draft.revision
        draft.message = nil
        await change()
        let message = draft.message
        // The user's edit moved the revision, but this one was dropped.
        if message == AppModel.changedMeanwhile {
            draft.message = nil
            return .error(AppModel.changedMeanwhile)
        }
        guard draft.revision != before else {
            draft.message = nil
            return message.map(ToolResult.error) ?? .text("Nothing changed.")
        }
        return .text([done(), message, mcpSummary(draft)].compactMap { $0 }.joined(separator: " "))
    }

    private func mcpSummary(_ draft: Draft) -> String {
        let layout = draft.layout
        let counts = layout.pages.map { String($0.entries.count) }.joined(separator: ", ")
        var text = "The draft has \(Self.count(layout.pages.count, "page")) (\(counts) items), \(layout.dock.count) in the dock"
        if !layout.parked.isEmpty { text += ", \(layout.parked.count) in Parking" }
        if !layout.toDelete.isEmpty { text += ", \(layout.toDelete.count) in To Delete" }
        return text + "."
    }

    private func mcpInstalled(_ udid: String) async throws -> [InstalledApp] {
        if let apps = model.installed[udid] { return apps }
        guard model.isConnected(udid) else { throw ToolError("Connect \(model.name(of: udid)) to see its installed apps.") }
        do {
            let apps = try await model.devices.installedApps(udid)
            model.installed[udid] = apps
            return apps
        } catch {
            throw ToolError(Problem(error, while: .reading, on: "device").message)
        }
    }

    private static func mcpDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    private static func count(_ n: Int, _ noun: String) -> String {
        "\(n) \(noun)\(n == 1 ? "" : "s")"
    }

    private static func mcpPNG(_ image: NSImage, size: Int) -> Data? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
