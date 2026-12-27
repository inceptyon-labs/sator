import AppKit
import DeviceService
import Foundation
import LayoutEngine
import Testing
@testable import Sator

/// A square PNG, told apart by its size.
private func png(_ size: Int) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

@MainActor
@Test func oldIconsGoButTheNewestStandsIn() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    func save(_ name: String, on device: String = udid, size: Int, daysAgo: Double) throws {
        let icons = folder.appending(path: "\(device)/Icons")
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        let file = icons.appending(path: name)
        try png(size).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-daysAgo * 86400)], ofItemAtPath: file.path)
    }
    try save("com.example.Maps@1.0.png", size: 1, daysAgo: 200)
    try save("com.example.Maps@2.0.png", size: 2, daysAgo: 120)
    try save("com.example.Maps@3.0.png", size: 3, daysAgo: 10)
    try save("com.example.Chess@1.0.png", size: 4, daysAgo: 300)
    try save("com.example.Golf@1.0.png", on: "0000-2", size: 5, daysAgo: 300)
    let assets = DeviceAssets(devices: DeviceService(), folder: folder, grids: folder.appending(path: "Grids"))
    await assets.load(udid)

    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "\(udid)/Icons").path).sorted()
            == ["com.example.Chess@1.0.png", "com.example.Maps@3.0.png"])
    func size(_ name: String) async -> Int? {
        await assets.icon(udid, id: "com.example.\(name)", modified: Date(timeIntervalSinceReferenceDate: 1.5), fetch: false)?.representations.first?.pixelsWide
    }
    #expect(await size("Maps") == 3)
    #expect(await size("Chess") == 4)
    // Another device's, when this one has none.
    #expect(await size("Golf") == 5)
    #expect(await size("Notes") == nil)
}

@MainActor
@Test func theGridOutlivesTheCaches() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let caches = folder.appending(path: "Caches")
    func loadedGrid() async -> HomeScreenMetrics? {
        let assets = DeviceAssets(devices: DeviceService(), folder: caches, grids: folder.appending(path: "Grids"))
        await assets.load(udid)
        return assets.metrics[udid]
    }
    // Where 0.1.1 kept it.
    let old = caches.appending(path: "\(udid)/metrics.plist")
    try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PlistValue.dict(["homeScreenWidth": .int(1024), "homeScreenHeight": .int(1366)]).binaryData().write(to: old)
    #expect(await loadedGrid()?.isPad == true)

    try FileManager.default.removeItem(at: caches)
    #expect(await loadedGrid()?.isPad == true)
}
