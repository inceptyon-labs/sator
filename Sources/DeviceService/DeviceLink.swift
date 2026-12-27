import Foundation
import IDeviceKit

/// The calls DeviceSession makes on an open connection to a device.
protocol DeviceLink: AnyObject {
    func iconState() throws -> Data
    func setIconState(_ payload: Data) throws
    func browseApps(options: Data) throws -> [Data]
    func uninstall(bundleID: String) throws
    func iconPNG(bundleID: String) throws -> Data
    func wallpaperPNG() throws -> Data
    func iconMetrics() throws -> Data
    func lockdownValue(_ key: String) throws -> Data
}

/// A device reached through idevice.
final class ConnectedDevice: DeviceLink {
    private let connection: DeviceConnection
    /// Reused, so reading a page of icons doesn't start the service once per icon.
    private var springBoard: SpringBoardClient?

    init(_ connection: DeviceConnection) {
        self.connection = connection
    }

    func iconState() throws -> Data { try openSpringBoard().iconState() }

    func setIconState(_ payload: Data) throws {
        // SpringBoard closes the client a write came on.
        defer { springBoard = nil }
        try openSpringBoard().setIconState(payload)
    }

    func browseApps(options: Data) throws -> [Data] { try InstallationProxyClient(connection).browse(options: options) }

    func uninstall(bundleID: String) throws { try InstallationProxyClient(connection).uninstall(bundleID: bundleID) }

    func iconPNG(bundleID: String) throws -> Data { try openSpringBoard().iconPNG(bundleID: bundleID) }

    func wallpaperPNG() throws -> Data { try openSpringBoard().homeScreenWallpaperPNG() }

    func iconMetrics() throws -> Data { try openSpringBoard().iconMetrics() }

    func lockdownValue(_ key: String) throws -> Data { try connection.lockdownValue(key) }

    private func openSpringBoard() throws -> SpringBoardClient {
        if let springBoard { return springBoard }
        let client = try SpringBoardClient(connection)
        springBoard = client
        return client
    }
}

/// Opens routes to one device.
struct RouteOpener: Sendable {
    let udid: String
    let pairings: PairingStore

    func open(_ route: Route) throws -> any DeviceLink {
        switch route {
        case .usbmux(let device): ConnectedDevice(try DeviceConnection.usbmux(device))
        case .wifi(let addresses): ConnectedDevice(try openWiFi(addresses))
        }
    }

    /// A locked, idle phone often fails the first connect (~3 s) while its Wi-Fi wakes, so this
    /// tries each address up to three times, but gives up on the device after 20 s in all.
    private func openWiFi(_ addresses: [Data]) throws -> DeviceConnection {
        let pairing = try loadPairing()
        var lastError: Error = DeviceServiceError("The device has no Wi-Fi address yet. Keep it unlocked and on the same Wi-Fi as this Mac.")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(20)
        for attempt in 1...3 {
            if attempt > 1 { Thread.sleep(forTimeInterval: 1) }
            for address in addresses {
                let remaining = deadline - clock.now
                guard remaining > .seconds(1) else { throw explained(lastError) }
                do {
                    return try connect(to: address, pairing: pairing, timeout: min(remaining, .seconds(10)))
                } catch {
                    lastError = error
                }
            }
        }
        throw explained(lastError)
    }

    private func loadPairing() throws -> Data {
        guard let pairing = try pairings.load(udid) else {
            throw DeviceServiceError("This device isn't paired for Wi-Fi. Connect the cable and pair it once.")
        }
        guard DeviceConnection.canVerifyDevice(pairing) else {
            throw DeviceServiceError("This device was paired for Wi-Fi by an older version of Sator, which couldn't check that the right device answers. Connect the cable and choose Pair for Wi-Fi again.")
        }
        return pairing
    }

    private func connect(to address: Data, pairing: Data, timeout: Duration) throws -> DeviceConnection {
        let (connection, updated) = try DeviceConnection.remotePairing(
            address: address, pairing: pairing, timeout: UInt64(timeout.components.seconds))
        if updated != pairing {
            do { try pairings.save(updated, for: udid) } catch {
                log.error("saving the updated Wi-Fi pairing failed: \(String(describing: error), privacy: .public)")
            }
        }
        return connection
    }

    private func explained(_ error: Error) -> Error {
        guard let failure = error as? IDeviceError else { return error }
        // A phone that hasn't been unlocked since it restarted answers the connection
        // but never the pairing check, so the attempt times out.
        if failure.isTimeout {
            return DeviceServiceError("The device didn't answer over Wi-Fi. If it restarted, unlock it once; after that it can be read while locked.")
        }
        return error
    }
}
