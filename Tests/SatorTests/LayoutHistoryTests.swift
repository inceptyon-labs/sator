import Foundation
import LayoutEngine
import Testing
@testable import Sator

private func layout(_ names: String...) -> Layout {
    Layout(dock: [app("Phone")], pages: [names.map(app)])
}

@MainActor
@Test func anImportedLayoutIsntTheOneTheDeviceHas() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let layouts = try await model(in: folder, editing: layout("Maps")).layouts
    let read = try #require(layouts.save(try layout("Maps", "Notes").iconState.binaryData(), udid: udid, source: "USB"))
    let imported = try layouts.add(LayoutFile(layout: layout("Notes", "Maps"), udid: udid, deviceName: nil, date: nil), to: udid)

    #expect(layouts.history[udid]?.map(\.source) == ["Imported", "USB"])
    #expect(layouts.isLatestRead(read) && !layouts.isLatestRead(imported))
    // The next read finds what was there before the import.
    let next = try #require(layouts.save(try layout("Maps", "Notes").iconState.binaryData(), udid: udid, source: "USB"))
    #expect(try #require(layouts.diff(from: read, to: next)).changedPlaces.isEmpty)
    #expect(layouts.isLatestRead(next))
}

@MainActor
@Test func aFailedSaveSaysWhyUntilOneWorks() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let layouts = try await model(in: folder, editing: layout("Maps")).layouts
    let data = try layout("Maps").iconState.binaryData()
    // A file where the snapshots' folder goes.
    let blocked = folder.appending(path: "Snapshots")
    try Data().write(to: blocked)

    #expect(layouts.save(data, udid: udid, source: "USB") == nil)
    #expect(layouts.historyError?.hasPrefix("Saving the layout failed") == true)
    #expect(throws: ExportError.self) {
        try layouts.add(LayoutFile(layout: layout("Maps"), udid: udid, deviceName: nil, date: nil), to: udid)
    }

    try FileManager.default.removeItem(at: blocked)
    #expect(layouts.save(data, udid: udid, source: "USB") != nil)
    #expect(layouts.historyError == nil)
}
