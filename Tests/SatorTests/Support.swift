import DeviceService
import Foundation
import LayoutEngine
@testable import Sator

let udid = "0000-1"

func app(_ name: String) -> Item {
    Item(raw: [
        "bundleIdentifier": .string("com.example.\(name)"),
        "displayIdentifier": .string("com.example.\(name)"),
        "displayName": .string(name)
    ])
}

func installed(_ name: String, type: InstalledApp.AppType = .user) -> InstalledApp {
    InstalledApp(bundleID: "com.example.\(name)", name: name, type: type)
}

func names(_ entries: [EditableLayout.Entry]) -> [String] {
    entries.map { $0.item.displayName ?? $0.appID ?? "?" }
}

@MainActor
func id(_ name: String, in draft: Draft) -> Int {
    let layout = draft.layout
    return (layout.dock + layout.pages.flatMap(\.entries) + layout.parked + layout.toDelete)
        .flatMap { [$0] + $0.contents }.first { $0.item.displayName == name }!.id
}

func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
}

/// A model that keeps everything in `folder` and looks for no devices, with a draft of `layout` open.
@MainActor
func model(in folder: URL, editing layout: Layout, installed: [InstalledApp] = [],
           license: License = License(isRequired: false)) async throws -> AppModel {
    let grids = folder.appending(path: "Grids")
    try FileManager.default.createDirectory(at: grids, withIntermediateDirectories: true)
    try PlistValue.dict(["homeScreenIconColumns": .int(4)]).binaryData().write(to: grids.appending(path: "\(udid).plist"))
    let devices = DeviceService()
    let assets = DeviceAssets(devices: devices, folder: folder.appending(path: "Caches"), grids: grids)
    await assets.load(udid)
    let model = AppModel(devices: devices, assets: assets, layouts: LayoutHistory(folder: folder, assets: assets),
                         inbox: NewAppInbox(file: folder.appending(path: "inbox.plist")), license: license)
    model.installed[udid] = installed
    model.draft = Draft(udid: udid, base: layout, baseDate: .now, pins: [], metrics: .phone)
    return model
}
