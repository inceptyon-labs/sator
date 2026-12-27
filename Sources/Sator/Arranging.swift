import AppKit
import Foundation
import LayoutEngine
import OSLog

private let log = Logger(subsystem: "com.inceptyon.sator", category: "arranging")

/// App Store categories by bundle id, from Apple's iTunes lookup, cached in Caches.
@MainActor
final class CategoryStore {
    private let file = URL.cachesDirectory.appending(path: "com.inceptyon.sator/categories.plist")
    /// What to say when apps' categories are needed and the lookup didn't answer for all of them.
    static let unreachable = "Couldn't look up App Store categories. Check the internet connection and try again."
    /// "" means looked up and not found.
    private var categories: [String: String]?

    /// Categories for apps, looking up the ones not cached. Returns what's known; an app the
    /// App Store doesn't list, or one the lookup couldn't reach, is missing.
    func categories(for ids: [String]) async -> [String: String] {
        let missing = Array(Set(ids.filter { load()[$0] == nil })).sorted()
        for start in stride(from: 0, to: missing.count, by: 50) {
            let chunk = Array(missing[start..<min(start + 50, missing.count)])
            do {
                let found = try await lookUp(chunk)
                // Another lookup may have added to it meanwhile.
                categories = load().merging(chunk.map { ($0, found[$0] ?? "") }) { $1 }
            } catch {
                // The whole error holds the URL, which lists the apps.
                let error = error as NSError
                log.error("category lookup failed: \(error.domain, privacy: .public) \(error.code)")
                break
            }
        }
        let data = try? PropertyListEncoder().encode(load())
        await Self.write(data, to: file)
        return known(for: ids)
    }

    /// Categories already looked up, without asking for more.
    func known(for ids: [String]) -> [String: String] {
        load().filter { ids.contains($0.key) && !$0.value.isEmpty }
    }

    /// Whether the lookup has answered for the app, with a category or with none.
    func isKnown(_ id: String) -> Bool { load()[id] != nil }

    private func load() -> [String: String] {
        if let categories { return categories }
        let loaded = (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([String: String].self, from: $0) }
        categories = loaded ?? [:]
        return categories!
    }

    private func lookUp(_ ids: [String]) async throws -> [String: String] {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [
            URLQueryItem(name: "bundleId", value: ids.joined(separator: ",")),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier.lowercased() ?? "us"),
            URLQueryItem(name: "entity", value: "software")
        ]
        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        struct Results: Decodable {
            struct App: Decodable {
                let bundleId: String?
                let primaryGenreName: String?
            }
            let results: [App]
        }
        var found: [String: String] = [:]
        for app in try JSONDecoder().decode(Results.self, from: data).results {
            if let id = app.bundleId, let genre = app.primaryGenreName { found[id] = genre }
        }
        return found
    }

    @concurrent private nonisolated static func write(_ data: Data?, to url: URL) async {
        guard let data else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// An icon's main color as a sort key: colored icons by hue, red first, then the gray ones
/// from light to dark.
@MainActor func colorKey(_ image: NSImage) -> Double {
    let size = 16
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 3 }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()

    // The hue that covers the most saturated pixels, in 12 buckets.
    var buckets = [Double](repeating: 0, count: 12)
    var hues = [[Double]](repeating: [], count: 12)
    var brightness = 0.0
    var count = 0.0
    for x in 0..<size {
        for y in 0..<size {
            guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5 else { continue }
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            brightness += b
            count += 1
            guard s > 0.25, b > 0.2 else { continue }
            let bucket = min(11, Int(h * 12))
            buckets[bucket] += s
            hues[bucket].append(h)
        }
    }
    guard count > 0 else { return 3 }
    let saturated = buckets.reduce(0, +)
    if saturated < count * 0.15 {
        return 2 + (1 - brightness / count)
    }
    let best = buckets.indices.max { buckets[$0] < buckets[$1] }!
    return hues[best].reduce(0, +) / Double(hues[best].count)
}
