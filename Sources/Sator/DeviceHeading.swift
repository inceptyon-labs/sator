import DeviceService
import SwiftUI

/// A device's name and how it's connected, for the sidebar and the menu.
struct DeviceHeading: View {
    let model: AppModel
    let device: DeviceEntry

    /// Where the name starts, for lining up what's under it.
    static let indent = 32.0

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: model.isPad(device.udid) ? "ipad" : "iphone")
                .font(.title2)
                .foregroundStyle(device.info == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(width: Self.indent - 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(device.name).font(.headline).foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if model.isReading(device.udid) {
                        ProgressView().controlSize(.mini)
                    } else if device.info != nil {
                        Button("Read Now", systemImage: "arrow.clockwise") { model.read(device.udid) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Read the Home Screen now")
                    }
                }
                HStack(spacing: 5) {
                    StatusDot(isOn: device.info != nil)
                    Text(device.info.map(connectionStatus) ?? "Not connected").foregroundStyle(.secondary)
                    if let info = device.info, info.usbDevice != nil, !info.isPairedForWiFi {
                        Text("·").foregroundStyle(.secondary).accessibilityHidden(true)
                        if model.pairing.contains(device.udid) {
                            Text("Pairing…").foregroundStyle(.secondary)
                        } else {
                            Button("Pair for Wi-Fi") { model.pairForWiFi(device.udid) }
                                .buttonStyle(.link)
                                .help("Pair once with the cable, and Sator can reach it over Wi-Fi")
                        }
                    }
                }
                .font(.caption)
            }
            .lineLimit(1)
        }
    }
}

extension AppModel {
    /// Why pairing a device or reading it failed, while that's still so.
    func problems(_ device: DeviceEntry) -> [String] {
        var problems = [pairingErrors[device.udid]].compactMap(\.self)
        if device.info != nil, case .failed(let message) = reads[device.udid] { problems.append(message) }
        return problems
    }
}

/// Something that went wrong, in small type beside a warning sign.
struct ProblemNote: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            // Rows in the sidebar show one line unless told otherwise.
            Text(message).foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
    }
}
