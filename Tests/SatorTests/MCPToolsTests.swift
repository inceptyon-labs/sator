import Foundation
import LayoutEngine
import Testing
@testable import Sator

private let folder = Item(raw: ["displayName": .string("Tools"), "listType": .string("folder"),
                                "iconLists": .array([.array([app("Clock").value, app("Files").value])])])
private let home = Layout(dock: [app("Phone")], pages: [[app("Notes"), app("Maps"), folder], [app("Chess")]])
private let apps = ["Phone", "Notes", "Maps", "Clock", "Files", "Chess", "Golf"].map { installed($0) } + [installed("Tips", type: .system)]

/// Runs a tool and returns its text. A refusal starts with "Refused: ".
@MainActor
private func run(_ name: String, _ arguments: JSON = [:], on model: AppModel) async throws -> String {
    let tool = try #require(MCPTools.all.first { $0.name == name })
    do {
        let result = try await tool.run(model, arguments)
        return (result.isError ? "Refused: " : "") + result.content.compactMap { $0["text"]?.string }.joined(separator: "\n")
    } catch let error as ToolError {
        return "Refused: \(error.message)"
    }
}

@MainActor
@Test func theArrangeToolOffersEveryPreset() async throws {
    let names = ["fill_pages_from_start", "make_category_folders", "take_apps_out_of_every_folder",
                 "move_offloaded_to_app_library", "keep_only_page_1"]
    let tool = try #require(MCPTools.all.first { $0.name == "arrange" })
    #expect(tool.properties["preset"]?["enum"] == .array(names.map(JSON.string)))
    #expect(tool.description == """
        Runs one of Sator's arrangements on the draft. fill_pages_from_start: every page's items from page 1 on, \
        as many to a page as fit, closing gaps and empty pages. make_category_folders: on each page, apps in folders \
        by App Store category, two or more to a folder. take_apps_out_of_every_folder. move_offloaded_to_app_library. \
        keep_only_page_1: the apps on the other pages go to the App Library, and their widgets and web clips to Parking.
        """)

    let files = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: files) }
    let model = try await model(in: files, editing: home)
    for arguments: JSON in [[:], ["preset": "sort"], ["preset": 1]] {
        #expect(try await run("arrange", arguments, on: model) == "Refused: Give preset: fill_pages_from_start, make_category_folders, take_apps_out_of_every_folder, move_offloaded_to_app_library or keep_only_page_1.")
    }
    #expect(try await run("arrange", ["preset": "make_category_folders", "pages": [3]], on: model)
        == "Refused: The draft has 2 pages; there's no page 3.")
    #expect(try await run("arrange", ["preset": "keep_only_page_1"], on: model)
        == "Kept only page 1. The draft has 1 page (3 items), 1 in the dock.")
}

@MainActor
@Test func argumentsThatDontFitAreRefusedAndChangeNothing() async throws {
    let files = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: files) }
    let model = try await model(in: files, editing: home, installed: apps)
    let draft = try #require(model.draft)
    let maps = JSON.int(id("Maps", in: draft))
    let refusals: [(String, JSON, String)] = [
        ("move_items", ["to": "dock"], "Give either ids or app_library_apps."),
        ("move_items", ["ids": [maps], "app_library_apps": ["com.example.Golf"], "to": "dock"], "Give either ids or app_library_apps."),
        ("move_items", ["ids": [99], "to": "dock"], "The draft has no item 99. Call get_layout for the current ids."),
        ("move_items", ["ids": [maps]], "Give to: page, new_page, before, after, folder, dock, parking or cell."),
        ("move_items", ["ids": [maps], "to": "page"], "Say which page, 1 to 2."),
        ("move_items", ["ids": [maps], "to": "page", "page": 0], "The draft has 2 pages; there's no page 0."),
        ("move_items", ["ids": [maps], "to": "new_page", "page": 4], "A new page can go at 1 to 3."),
        ("move_items", ["ids": [maps], "to": "before"], "Give target: the id of an item in the draft."),
        ("move_items", ["ids": [maps], "to": "folder", "target": maps], "Item \(maps.int!) isn't a folder."),
        ("move_items", ["ids": [maps], "to": "cell", "page": 1, "row": 7, "column": 1], "Give row 1 to 6 and column 1 to 4."),
        ("move_items", ["app_library_apps": ["com.example.Maps"], "to": "dock"],
         "Not in the App Library: com.example.Maps. get_app_library lists what is."),
        ("delete_apps", ["app_library_apps": ["com.example.Tips"]],
         "Tips comes with iOS, so it can only be deleted on the device."),
        ("make_folder", ["ids": [maps], "name": "  "], "Give the folder a name."),
        ("take_apart_folders", ["ids": [maps]], "Only folders can be taken apart."),
        ("sort", ["scope": "page", "page": 1], "Give by: name, color or category."),
        ("sort", ["scope": "shelf", "by": "name"], "Give scope: page, every_page, all_pages_as_one, folder, dock or parking."),
        ("get_icons", [:], "Give ids or bundle_ids."),
        ("undo", [:], "Nothing to undo.")
    ]
    for (tool, arguments, refusal) in refusals {
        #expect(try await run(tool, arguments, on: model) == "Refused: \(refusal)")
    }
    #expect(!draft.hasChanges && draft.revision == 0)
}

@MainActor
@Test func toolsEditTheOpenDraftWithUndoAndDontApplyIt() async throws {
    let files = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: files) }
    let model = try await model(in: files, editing: home, installed: apps)
    let draft = try #require(model.draft)

    #expect(try await run("move_items", ["ids": [.int(id("Maps", in: draft))], "to": "cell", "page": 1, "row": 3, "column": 2], on: model)
        == "Moved 1 item. The draft has 2 pages (3, 1 items), 1 in the dock.")
    #expect(draft.layout.cell(of: id("Maps", in: draft)) == Cell(column: 1, row: 2))
    #expect(try await run("undo", on: model).hasPrefix("Undid the last edit."))
    #expect(try await run("sort", ["scope": "page", "page": 1, "by": "name"], on: model).hasPrefix("Sorted."))
    #expect(names(draft.layout.pages[0].entries) == ["Maps", "Notes", "Tools"])
    #expect(try await run("move_items", ["app_library_apps": ["com.example.Golf"], "to": "after", "target": .int(id("Chess", in: draft))], on: model)
        == "Added 1 app from the App Library. The draft has 2 pages (3, 2 items), 1 in the dock.")
    #expect(draft.layout.pages[1].entries.map(\.appID) == ["com.example.Chess", "com.example.Golf"])
    #expect(try await run("delete_apps", ["ids": [.int(id("Tools", in: draft))]], on: model)
        .hasPrefix("Put Clock and Files in To Delete. When the user applies, Sator asks them to confirm"))
    #expect(names(draft.layout.toDelete) == ["Clock", "Files"])

    #expect(model.draft === draft && draft.canUndo && model.applying == nil)
    #expect(try await run("get_apply_status", on: model) == "No list of changes is open in Sator.")
}

@MainActor
@Test func toolsLeaveADraftUnderReviewAlone() async throws {
    let files = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: files) }
    let model = try await model(in: files, editing: home)
    let draft = try #require(model.draft)
    model.applying = ApplySession(udid: udid, source: .draft(draft))
    let refusal = "Refused: The list of changes is open in Sator. The user has to close it before the draft can change."
    for tool in ["move_items", "move_to_app_library", "delete_apps", "make_folder", "rename_folder", "take_apart_folders",
                 "add_page", "delete_page", "move_page", "sort", "arrange", "undo", "redo"] {
        #expect(try await run(tool, on: model) == refusal)
    }
    #expect(try await run("get_apply_status", on: model) == "Sator is reading the device to make the list of changes.")
    model.applying = nil
    model.draft = nil
    #expect(try await run("move_items", on: model) == "Refused: No draft is open. Call start_editing first.")
}
