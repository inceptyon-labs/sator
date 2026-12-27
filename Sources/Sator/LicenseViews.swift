import SwiftUI

/// Takes a license key, or leads to buying one.
struct LicenseEntry: View {
    let license: License
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("License key", text: $key, prompt: Text("License key"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .onSubmit(activate)
                Button(license.isWorking ? "Activating…" : "Activate", action: activate)
                    .disabled(license.isWorking || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let problem = license.problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                Link("Buy a License (\(Polar.price))", destination: Polar.checkout)
                Link("Manage Your Macs", destination: Polar.portal)
            }
            Text("Activating sends the key and this Mac's name to Polar, which sells the licenses. Sator checks the key there once a day.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func activate() {
        Task { await license.activate(key) }
    }
}

/// Settings ▸ License, in builds that need one.
struct LicenseSettings: View {
    let license: License

    var body: some View {
        Form {
            if let receipt = license.receipt {
                Section {
                    LabeledContent("Licensed to", value: receipt.email ?? "You")
                    LabeledContent("Activated", value: receipt.date.formatted(date: .abbreviated, time: .omitted))
                    Button(license.isWorking ? "Deactivating…" : "Deactivate This Mac") { Task { await license.deactivate() } }
                        .disabled(license.isWorking)
                    if let problem = license.problem {
                        Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("A license covers 3 Macs. Deactivate one to use it on another.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    Text("A license unlocks Apply: writing a layout to your iPhone or iPad, and deleting apps from it. You pay once, for 3 Macs. Everything else is free.")
                        .fixedSize(horizontal: false, vertical: true)
                    LicenseEntry(license: license)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 250)
    }
}
