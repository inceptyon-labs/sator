import AppKit
import CoreImage
import DeviceService
import LayoutEngine
import Observation
import OSLog

private let log = Logger(subsystem: "com.inceptyon.sator", category: "assets")

/// Icons, wallpapers and grid metrics. They come from the device and are kept, so history and
/// devices that are away still render: grid metrics with the snapshots, since a layout can't be
/// drawn right or edited without them, and the rest in Caches.
@MainActor
@Observable
final class DeviceAssets {
    /// Blurred, small: the preview shows page 1's icons and widget contents.
    private(set) var wallpapers: [String: NSImage] = [:]
    /// The wallpaper's colors alone, for behind the pages.
    private(set) var ambients: [String: NSImage] = [:]
    private(set) var metrics: [String: HomeScreenMetrics] = [:]
    /// Goes up after each read, so icons that failed to load try again.
    private(set) var epochs: [String: Int] = [:]

    @ObservationIgnored private let devices: DeviceService
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let grids: URL
    /// Enough for two full devices, about 100 MB. Icons on screen are held by their views too.
    @ObservationIgnored private let icons = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 600
        return cache
    }()
    @ObservationIgnored private var loading: [String: Task<NSImage?, Never>] = [:]
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var loads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var refreshing: Set<String> = []
    @ObservationIgnored private var savingIcons: Set<String> = []
    /// The newest saved icon of each app, by device folder: as listed once, when an icon first
    /// needs a stand-in, and the ones saved since Sator started.
    @ObservationIgnored private lazy var listedIcons = Task { [folder] in await Self.newestIcons(in: folder) }
    @ObservationIgnored private var newIcons: [String: [String: IconFile]] = [:]

    /// `folder` holds the icons and wallpapers, and `grids` the grid metrics.
    init(devices: DeviceService, folder: URL = URL.cachesDirectory.appending(path: "com.inceptyon.sator"), grids: URL) {
        self.devices = devices
        self.folder = folder
        self.grids = grids
    }

    /// Loads a device's cached wallpaper and metrics, once. A call while it's loading waits for it.
    func load(_ udid: String) async {
        let task = loads[udid] ?? Task { await readCache(udid) }
        loads[udid] = task
        await task.value
    }

    private func readCache(_ udid: String) async {
        if wallpapers[udid] == nil, let data = await Self.read(file(udid, "wallpaper.png")),
           let image = await Self.backdrop(data) {
            wallpapers[udid] = image
            ambients[udid] = await Self.ambient(data)
        }
        await readGrid(udid)
        await Self.removeOldIcons(in: file(udid, "Icons"))
    }

    private func readGrid(_ udid: String) async {
        guard metrics[udid] == nil else { return }
        var data = await Self.read(gridFile(udid))
        if data == nil {
            // Up to 0.1.1 it was in Caches.
            data = await Self.read(file(udid, "metrics.plist"))
            if let data { await Self.write(data, to: gridFile(udid)) }
        }
        // A read from the device may have come first.
        guard metrics[udid] == nil, let data, let value = try? PlistValue(propertyList: data) else { return }
        metrics[udid] = HomeScreenMetrics(value)
    }

    /// After a read: fetches the wallpaper and metrics again, and lets icons that failed try again.
    func refresh(_ udid: String) async {
        failed = failed.filter { !$0.hasPrefix("\(udid)/") }
        epochs[udid, default: 0] += 1
        guard refreshing.insert(udid).inserted else { return }
        defer { refreshing.remove(udid) }
        do {
            let value = try await devices.iconMetrics(udid)
            metrics[udid] = HomeScreenMetrics(value)
            await Self.write(try value.binaryData(), to: gridFile(udid))
        } catch {
            log.error("metrics for \(udid, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
        do {
            let data = try await devices.wallpaperPNG(udid)
            if let image = await Self.backdrop(data) {
                wallpapers[udid] = image
                ambients[udid] = await Self.ambient(data)
            }
            await Self.write(data, to: file(udid, "wallpaper.png"))
        } catch {
            log.error("wallpaper for \(udid, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// An icon already in memory.
    func cachedIcon(_ udid: String, id: String, modified: Date?) -> NSImage? {
        icons.object(forKey: "\(udid)/\(Self.iconName(id, modified))" as NSString)
    }

    /// An icon from memory, the disk cache or, when `fetch` is set, the device. `id` is a
    /// bundle id, or a web clip's display id; `modified` is the item's iconModDate, so a
    /// changed icon is a new entry. The device only has its current icons, so set `fetch`
    /// only for the latest layout's: a fetched icon is cached under the version asked for.
    /// Until there's one, another version of the app's icon stands in, or another device's.
    func icon(_ udid: String, id: String, modified: Date?, fetch: Bool) async -> NSImage? {
        if let image = await ownIcon(udid, id: id, modified: modified, fetch: fetch) { return image }
        return await borrowed(Self.safe(id), for: udid).flatMap(NSImage.init(data:))
    }

    /// Keeps the icons of a layout just read, so it can be shown while the device is away. One at
    /// a time, so other requests to the device get their turn.
    func saveIcons(of layout: LayoutEngine.Layout, _ udid: String) async {
        guard savingIcons.insert(udid).inserted else { return }
        defer { savingIcons.remove(udid) }
        var misses = 0
        for icon in layout.allItems.compactMap(\.icon) {
            let url = file(udid, "Icons/\(Self.iconName(icon.id, icon.modified))")
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            let saved = await ownIcon(udid, id: icon.id, modified: icon.modified, fetch: true) != nil
            misses = saved ? 0 : misses + 1
            // The device has most likely gone.
            guard misses < 3 else { return }
        }
    }

    private func ownIcon(_ udid: String, id: String, modified: Date?, fetch: Bool) async -> NSImage? {
        let name = Self.iconName(id, modified)
        let key = "\(udid)/\(name)"
        if let image = icons.object(forKey: key as NSString) { return image }
        if let task = loading[key] { return await task.value }
        let url = file(udid, "Icons/\(name)")
        let fetch = fetch && !failed.contains(key)
        let task = Task { () -> NSImage? in
            if let data = await Self.read(url), let image = NSImage(data: data) { return image }
            guard fetch else { return nil }
            do {
                let data = try await devices.iconPNG(udid, bundleID: id)
                await Self.write(data, to: url)
                newIcons[Self.folderName(udid), default: [:]][Self.safe(id)] = IconFile(url: url, saved: .now)
                return NSImage(data: data)
            } catch {
                failed.insert(key)
                log.debug("an icon failed: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
        loading[key] = task
        let image = await task.value
        loading[key] = nil
        if let image { icons.setObject(image, forKey: key as NSString) }
        return image
    }

    /// A file name for the icon's version. Ids come from layouts, imported ones included, so
    /// anything but letters, digits, dots and dashes becomes "_".
    private static func iconName(_ id: String, _ modified: Date?) -> String {
        let version = modified.map { "\($0.timeIntervalSinceReferenceDate)" } ?? "none"
        return safe("\(id)@\(version)") + ".png"
    }

    private static func safe(_ name: String) -> String {
        String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "@") ? $0 : "_" })
    }

    private func file(_ udid: String, _ name: String) -> URL {
        folder.appending(path: Self.folderName(udid)).appending(path: name)
    }

    private func gridFile(_ udid: String) -> URL {
        grids.appending(path: Self.folderName(udid) + ".plist")
    }

    private static func folderName(_ udid: String) -> String { isValidUDID(udid) ? udid : "_" }

    /// Blurs the preview once, at a small size, instead of on every frame.
    @concurrent private nonisolated static func backdrop(_ data: Data) async -> NSImage? {
        blurred(data, width: 220, sigma: 9)
    }

    /// Blurred until no shape is left, and a little more vivid, since it's drawn faint.
    @concurrent private nonisolated static func ambient(_ data: Data) async -> NSImage? {
        blurred(data, width: 160, sigma: 34, saturation: 1.5)
    }

    private nonisolated static func blurred(_ data: Data, width: Double, sigma: Double, saturation: Double = 1) -> NSImage? {
        guard let image = CIImage(data: data), image.extent.width > 0 else { return nil }
        let scale = width / image.extent.width
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        var blurred = small.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: small.extent)
        if saturation != 1 {
            blurred = blurred.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation])
        }
        guard let cgImage = CIContext().createCGImage(blurred, from: small.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: small.extent.size)
    }

    private struct IconFile {
        let url: URL
        let saved: Date
    }

    /// The newest icon the device has for an app, whatever its version, or else any other device's.
    private func borrowed(_ id: String, for udid: String) async -> Data? {
        let listed = await listedIcons.value, own = Self.folderName(udid)
        func newest(_ device: String) -> IconFile? { newIcons[device]?[id] ?? listed[device]?[id] }
        let others = Set(listed.keys).union(newIcons.keys).subtracting([own])
        guard let icon = newest(own) ?? others.compactMap(newest).max(by: { $0.saved < $1.saved }) else { return nil }
        return await Self.read(icon.url)
    }

    @concurrent private nonisolated static func newestIcons(in folder: URL) async -> [String: [String: IconFile]] {
        let devices = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Dictionary(devices.map { ($0.lastPathComponent, savedIcons(in: $0.appending(path: "Icons")).compactMapValues(\.first)) }) { $1 }
    }

    /// Every update of an app saves another version of its icon. The ones older than 90 days go,
    /// except each app's newest, which then stands in for them in the history.
    @concurrent private nonisolated static func removeOldIcons(in icons: URL) async {
        let old = Date.now.addingTimeInterval(-90 * 86400)
        for icon in savedIcons(in: icons).values.flatMap({ $0.dropFirst() }) where icon.saved < old {
            try? FileManager.default.removeItem(at: icon.url)
        }
    }

    /// The icons saved in a device's folder, by app, newest first.
    private nonisolated static func savedIcons(in icons: URL) -> [String: [IconFile]] {
        let files = (try? FileManager.default.contentsOfDirectory(at: icons, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var byApp: [String: [IconFile]] = [:]
        for url in files {
            // The version comes after the last "@".
            guard let end = url.lastPathComponent.lastIndex(of: "@") else { continue }
            let saved = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            byApp[String(url.lastPathComponent[..<end]), default: []].append(IconFile(url: url, saved: saved))
        }
        return byApp.mapValues { $0.sorted { $0.saved > $1.saved } }
    }

    @concurrent private nonisolated static func read(_ url: URL) async -> Data? {
        try? Data(contentsOf: url)
    }

    @concurrent private nonisolated static func write(_ data: Data, to url: URL) async {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            // An icon's file is named after its app, and the whole error holds the path.
            let error = error as NSError
            log.error("caching a file failed: \(error.domain, privacy: .public) \(error.code)")
        }
    }
}
