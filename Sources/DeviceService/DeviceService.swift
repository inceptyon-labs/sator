import Foundation
import IDeviceKit
import LayoutEngine
import Observation

/// A device seen on any transport, merged by UDID.
public struct DeviceInfo: Sendable, Identifiable, Hashable {
    public let udid: String
    public var name: String?
    public var routes: [Route]
    public var isPairedForWiFi: Bool

    public var id: String { udid }
    public var transports: [Transport] { routes.map(\.transport) }
    public var usbDevice: UsbmuxDevice? {
        for case .usbmux(let device) in routes where device.link == .usb { return device }
        return nil
    }
}

/// Finds devices over usbmuxd (USB, Finder's Wi-Fi sync) and Bonjour (iOS 17+ Wi-Fi
/// pairing), and runs requests through one DeviceSession per device.
@MainActor
@Observable
public final class DeviceService {
    public private(set) var devices: [DeviceInfo] = []
    /// Called after `devices` changes.
    @ObservationIgnored public var onDevicesChanged: (([DeviceInfo]) -> Void)?

    @ObservationIgnored private let pairings = PairingStore()
    @ObservationIgnored private let discovery: Discovery
    @ObservationIgnored private let browser = RemotePairingBrowser()
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var muxDevices: [UsbmuxDevice] = []
    @ObservationIgnored private var muxFailing = false
    @ObservationIgnored private var services: [RemotePairingService] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var sessions: [String: DeviceSession] = [:]
    @ObservationIgnored private var naming: Set<String> = []
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    @ObservationIgnored private var names: [String: String] {
        get { defaults.dictionary(forKey: "deviceNames") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "deviceNames") }
    }

    public init() {
        IDevice.configureLogging()
        discovery = Discovery(pairings: pairings)
    }

    public func start() {
        guard pollTask == nil else { return }
        browser.onChange = { [weak self] services in
            log.debug("Wi-Fi services: \(services.map(\.name).sorted().joined(separator: ", "), privacy: .public)")
            self?.services = services
            self?.rebuild()
        }
        browser.start()
        pollTask = Task { [weak self, discovery] in
            while !Task.isCancelled {
                do {
                    let list = try await discovery.usbmuxDevices()
                    guard let self else { return }
                    muxFailing = false
                    if list != muxDevices {
                        muxDevices = list
                        rebuild()
                    }
                } catch {
                    // Keep the last list: one failed poll shouldn't make devices vanish.
                    if self?.muxFailing == false {
                        log.error("usbmuxd poll failed: \(String(describing: error), privacy: .public)")
                    }
                    self?.muxFailing = true
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// The name a device last reported, kept across launches.
    public func savedName(_ udid: String) -> String? {
        names[udid]
    }

    public func readLayout(_ udid: String) async throws -> LayoutRead {
        let read = try await session(udid).readLayout(routes: routes(udid))
        // It may have been renamed since.
        fetchName(udid)
        return read
    }

    /// Writes a layout with backup and readback; see `DeviceSession.apply`.
    public func apply(_ udid: String, _ request: ApplyRequest) async throws -> ApplyResult {
        try await session(udid).apply(request, routes: routes(udid))
    }

    public func installedApps(_ udid: String) async throws -> [InstalledApp] {
        try await session(udid).installedApps(routes: routes(udid))
    }

    /// The device's iOS build, such as "24C101".
    public func buildVersion(_ udid: String) async throws -> String? {
        try await session(udid).buildVersion(routes: routes(udid))
    }

    /// Deletes an app and its data from the phone.
    public func uninstall(_ udid: String, bundleID: String) async throws {
        try await session(udid).uninstall(bundleID, routes: routes(udid))
    }

    public func iconPNG(_ udid: String, bundleID: String) async throws -> Data {
        try await session(udid).iconPNG(bundleID: bundleID, routes: routes(udid))
    }

    public func wallpaperPNG(_ udid: String) async throws -> Data {
        try await session(udid).wallpaperPNG(routes: routes(udid))
    }

    public func iconMetrics(_ udid: String) async throws -> PlistValue {
        try await session(udid).iconMetrics(routes: routes(udid))
    }

    /// One-time pairing over USB so the device can be reached over Wi-Fi without the cable.
    public func pairForWiFi(_ udid: String) async throws {
        guard let usb = devices.first(where: { $0.udid == udid })?.usbDevice else {
            throw DeviceServiceError("Connect the device with a cable to pair it.")
        }
        try await session(udid).pairForWiFi(over: usb)
        await discovery.invalidatePairings()
        rebuild()
    }

    // MARK: - merging

    private func session(_ udid: String) -> DeviceSession {
        if let session = sessions[udid] { return session }
        let session = DeviceSession(udid: udid, pairings: pairings)
        sessions[udid] = session
        return session
    }

    private func routes(_ udid: String) -> [Route] {
        devices.first { $0.udid == udid }?.routes ?? []
    }

    /// Recomputes `devices` off the main actor; only the newest result is applied.
    private func rebuild() {
        generation += 1
        let current = generation
        let mux = muxDevices
        let services = self.services
        Task { [discovery] in
            let result = await discovery.routes(mux: mux, services: services)
            guard current == generation else { return }
            apply(result.routes, paired: result.paired)
        }
    }

    private func apply(_ routesByUDID: [String: [Route]], paired: Set<String>) {
        let names = self.names
        let updated = routesByUDID.map { udid, routes in
            DeviceInfo(udid: udid, name: names[udid], routes: routes, isPairedForWiFi: paired.contains(udid))
        }.sorted { ($0.name ?? $0.udid) < ($1.name ?? $1.udid) }

        let changed = updated != devices
        if changed { devices = updated }
        for device in updated where device.name == nil { fetchName(device.udid) }
        if changed { onDevicesChanged?(updated) }
    }

    private func fetchName(_ udid: String) {
        guard naming.insert(udid).inserted else { return }
        let session = session(udid)
        let routes = routes(udid)
        Task {
            defer { naming.remove(udid) }
            guard let name = try? await session.deviceName(routes: routes), name != names[udid] else { return }
            names[udid] = name
            rebuild()
        }
    }
}
