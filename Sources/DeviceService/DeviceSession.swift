import Foundation
import IDeviceKit
import LayoutEngine

/// A way to reach a device, in order of preference.
public enum Route: Sendable, Hashable, Comparable {
    case usbmux(UsbmuxDevice)
    case wifi(addresses: [Data])

    public var transport: Transport {
        switch self {
        case .usbmux(let device): device.link == .usb ? .usb : .wifiSync
        case .wifi: .wifi
        }
    }

    public static func < (lhs: Route, rhs: Route) -> Bool { lhs.transport < rhs.transport }
}

public enum Transport: Int, Sendable, Hashable, Comparable, CustomStringConvertible {
    case usb, wifiSync, wifi

    public var description: String {
        switch self {
        case .usb: "USB"
        case .wifiSync: "Wi-Fi sync"
        case .wifi: "Wi-Fi"
        }
    }

    public static func < (lhs: Transport, rhs: Transport) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct LayoutRead: Sendable {
    public let layout: Layout
    /// The layout exactly as SpringBoard sent it (binary plist).
    public let data: Data
    public let transport: Transport
    /// Time to open the connection, or nil when an open one was reused.
    public let connectTime: Duration?
    public let readTime: Duration
}

/// What to write, and the phone layout the change list was made from.
public struct ApplyRequest: Sendable {
    public let target: Layout
    /// Per page of `target`: SpringBoard id → cell, for items placed apart from the others.
    public let pins: [[String: Int]]
    /// The layout the change list was made from. Apply stops if the phone shows another.
    public let expected: Layout
    /// The pins of `expected`, sent with it if the write has to be undone.
    public let expectedPins: [[String: Int]]
    public let metrics: HomeScreenMetrics

    public init(target: Layout, pins: [[String: Int]], expected: Layout, expectedPins: [[String: Int]],
                metrics: HomeScreenMetrics) {
        self.target = target
        self.pins = pins
        self.expected = expected
        self.expectedPins = expectedPins
        self.metrics = metrics
    }
}

public struct ApplyResult: Sendable {
    public enum Outcome: Sendable {
        /// The readback matches what was written.
        case verified
        /// The readback didn't match, so the backup was written and read back.
        case rolledBack(Layout)
        /// The readback didn't match, and the backup couldn't be written or didn't read back as sent.
        case rollbackFailed(Layout)
    }

    public let outcome: Outcome
    /// The layout before the write: the backup.
    public let before: LayoutRead
    /// The layout last read: after the write, or after the rollback.
    public let after: LayoutRead
    public let writeTime: Duration
}

/// One device's connection and requests. idevice calls block, so the actor runs on its own
/// serial queue instead of the shared pool, and handles one request at a time.
public actor DeviceSession {
    public let udid: String
    private let queue: DispatchSerialQueue
    private let pairings: PairingStore
    private let openLink: @Sendable (Route) throws -> any DeviceLink
    private var link: (any DeviceLink)?
    private var connectedRoute: Route?

    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// `openLink` opens a route to the device; tests pass a stand-in.
    init(udid: String, pairings: PairingStore, openLink: (@Sendable (Route) throws -> any DeviceLink)? = nil) {
        self.udid = udid
        self.pairings = pairings
        self.openLink = openLink ?? { try RouteOpener(udid: udid, pairings: pairings).open($0) }
        queue = DispatchSerialQueue(label: "com.inceptyon.sator.device.\(udid)")
    }

    public func readLayout(routes: [Route]) throws -> LayoutRead {
        let clock = ContinuousClock()
        var connectTime: Duration?
        let result = try withLink(routes) { link, opened in
            connectTime = opened
            let start = clock.now
            let data = try link.iconState()
            return (data, clock.now - start)
        }
        return LayoutRead(layout: try Layout(iconState: result.0), data: result.0,
                          transport: connectedRoute?.transport ?? .usb, connectTime: connectTime, readTime: result.1)
    }

    /// Writes a layout: reads the phone and stops if it changed since the change list was
    /// made, writes, then reads back on a new SpringBoard client, since SpringBoard closes the
    /// one a write came on. A readback that doesn't match makes it write the backup.
    public func apply(_ request: ApplyRequest, routes: [Route]) throws -> ApplyResult {
        func matches(_ read: Layout, _ wanted: Layout) -> Bool {
            read.signature == wanted.signature && read.sameWidgetInstances(as: wanted)
        }
        let before = try readLayout(routes: routes)
        guard matches(before.layout, request.expected) else {
            throw DeviceServiceError("The Home Screen changed on the device since the list of changes was made. Review the changes again.")
        }
        // An app offloaded or reinstalled since the list was made is written in its form now.
        let installed = try installedApps(routes: routes)
        let target = request.target.matchingInstallState(installed)
        let payload = try target.writePayload(installed: installed, pins: request.pins, metrics: request.metrics).binaryData()
        let clock = ContinuousClock()
        let start = clock.now
        var writeError: Error?
        do { try write(payload, routes: routes) } catch { writeError = error }
        let writeTime = clock.now - start
        let after: LayoutRead
        do {
            after = try readLayout(routes: routes)
        } catch {
            let sent = writeError.map { "Sending the layout failed (\($0)), and" } ?? "The layout was sent, but"
            throw DeviceServiceError("\(sent) the device couldn't be read back (\(error)). The layout from before is in history; restore it if the Home Screen looks wrong.")
        }
        if matches(after.layout, target) {
            // Reads don't show gaps, so when only pins changed, the readback looks like the
            // layout from before and only a write without an error counts.
            if writeError == nil || !matches(before.layout, target) {
                return ApplyResult(outcome: .verified, before: before, after: after, writeTime: writeTime)
            }
            throw writeError!
        }
        if let writeError, matches(after.layout, before.layout) {
            throw writeError
        }
        log.error("readback differs from the write (\(writeError.map { "failed: \($0)" } ?? "no error", privacy: .public)); writing the backup")
        do {
            let backup = try before.layout.matchingInstallState(installed)
                .writePayload(installed: installed, pins: request.expectedPins, metrics: request.metrics).binaryData()
            try write(backup, routes: routes)
        } catch {
            // The backup may have arrived anyway; the read below tells.
            log.error("writing the backup failed: \(String(describing: error), privacy: .public)")
        }
        guard let restored = try? readLayout(routes: routes) else {
            // What the phone shows now is unknown; the mismatched read is the last one seen.
            return ApplyResult(outcome: .rollbackFailed(after.layout), before: before, after: after, writeTime: writeTime)
        }
        let outcome: ApplyResult.Outcome = matches(restored.layout, before.layout)
            ? .rolledBack(after.layout) : .rollbackFailed(after.layout)
        return ApplyResult(outcome: outcome, before: before, after: restored, writeTime: writeTime)
    }

    /// Sends setIconState. Sending the same payload twice is harmless, so a stale connection
    /// can be replaced and the write sent again.
    private func write(_ payload: Data, routes: [Route]) throws {
        try withLink(routes) { link, _ in try link.setIconState(payload) }
    }

    /// Installed User and System apps, offloaded placeholders included.
    public func installedApps(routes: [Route]) throws -> [InstalledApp] {
        let options = try PlistValue.dict([
            "ApplicationType": .string("Any"),
            "ShowPlaceholders": .bool(true),
            "ReturnAttributes": .array(InstalledApp.browseAttributes.map(PlistValue.string))
        ]).binaryData()
        let entries = try withLink(routes) { link, _ in try link.browseApps(options: options) }
        return try entries.compactMap { InstalledApp(try PlistValue(propertyList: $0)) }
    }

    /// Deletes an app and its data. An app that's already gone counts as deleted, as when the
    /// phone deleted it but the answer didn't arrive.
    public func uninstall(_ bundleID: String, routes: [Route]) throws {
        do {
            try withLink(routes) { link, _ in try link.uninstall(bundleID: bundleID) }
        } catch {
            if let apps = try? installedApps(routes: routes), !apps.contains(where: { $0.bundleID == bundleID }) { return }
            throw error
        }
    }

    public func iconPNG(bundleID: String, routes: [Route]) throws -> Data {
        try withLink(routes) { link, _ in try link.iconPNG(bundleID: bundleID) }
    }

    public func wallpaperPNG(routes: [Route]) throws -> Data {
        try withLink(routes) { link, _ in try link.wallpaperPNG() }
    }

    /// Grid and icon metrics as SpringBoard reports them.
    public func iconMetrics(routes: [Route]) throws -> PlistValue {
        try PlistValue(propertyList: withLink(routes) { link, _ in try link.iconMetrics() })
    }

    public func deviceName(routes: [Route]) throws -> String? {
        try withLink(routes) { link, _ in try PlistValue(propertyList: link.lockdownValue("DeviceName")).string }
    }

    /// The iOS build, such as "24C101".
    public func buildVersion(routes: [Route]) throws -> String? {
        try withLink(routes) { link, _ in try PlistValue(propertyList: link.lockdownValue("BuildVersion")).string }
    }

    /// Pairs over USB for Wi-Fi and stores the record in the Keychain.
    public func pairForWiFi(over device: UsbmuxDevice) throws {
        let record: Data
        do { record = try DeviceConnection.pairOverUSB(device) } catch { throw explained(error, on: .usbmux(device)) ?? error }
        try pairings.save(record, for: udid)
    }

    // MARK: - connection

    /// Runs `body` on a link to the device. The open one is reused only while its route is still the
    /// best available; otherwise, or if `body` fails on it, each route is tried in order of
    /// preference until `body` succeeds. Opening a usbmuxd route does no I/O, so a stale
    /// route only shows up as `body` failing. `body` may run more than once: use it for reads.
    private func withLink<T>(_ routes: [Route], _ body: (any DeviceLink, Duration?) throws -> T) throws -> T {
        let ordered = routes.sorted()
        if let link, let connectedRoute, connectedRoute == ordered.first {
            do { return try body(link, nil) } catch {}
        }
        link = nil
        connectedRoute = nil
        var lastError: Error = DeviceServiceError("The device isn't reachable. Keep it unlocked and on the same Wi-Fi as this Mac, or connect the cable.")
        // Says more than a later route that only didn't answer.
        var knownError: Error?
        let clock = ContinuousClock()
        for route in ordered {
            let start = clock.now
            do {
                let opened = try openLink(route)
                let result = try body(opened, clock.now - start)
                link = opened
                connectedRoute = route
                return result
            } catch {
                lastError = error
                knownError = knownError ?? explained(error, on: route)
            }
        }
        throw knownError ?? lastError
    }

    /// What to tell the user if `error` means that the device is locked, or that what answered
    /// couldn't prove it's this device.
    private func explained(_ error: Error, on route: Route) -> Error? {
        guard let error = error as? IDeviceError else { return nil }
        if error.isLocked { return DeviceServiceError("The device is locked. Unlock it and try again.") }
        guard error.isUnverifiedPeer else { return nil }
        let message = switch route.transport {
        case .usb: "The device on the cable couldn't prove it's the one this Mac trusts, so Sator didn't connect. On the device, open Settings > General > Transfer or Reset and reset Location & Privacy, then connect the cable again and tap Trust."
        case .wifiSync: "What answered over Wi-Fi couldn't prove it's this device, so Sator didn't connect. Connect the cable and try again."
        case .wifi: "What answered over Wi-Fi couldn't prove it's this device, so Sator didn't connect. If you erased or restored the device, connect the cable and pair it again."
        }
        return DeviceServiceError(message)
    }
}
