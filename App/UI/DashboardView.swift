import SwiftUI
import CoreVitalsKit

struct DashboardView: View {
    let coordinator: VitalsCoordinator

    var body: some View {
        List {
            // Two sensors belong here, so the button stays until both are paired —
            // gating on "any accessory paired" would strand the second sensor with
            // no way to ever add it.
            if coordinator.accessories.accessories.count < 2 {
                Section {
                    Button(coordinator.accessories.isPaired ? "Add second sensor…" : "Pair sensors…") {
                        Task { await coordinator.presentPicker() }
                    }
                    if let error = coordinator.pickerError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("CoreVitals uses Apple's accessory picker. It can only see the sensors you choose here — never any other Bluetooth device. If a sensor is missing here, check Settings > Bluetooth: a device iOS already holds a pairing for is hidden from this picker until you Forget it.")
                }
            }

            Section("Live") {
                row("Heart rate", value: coordinator.heartRate.map { "\($0) bpm" })
                row("HRV (SDNN)", value: coordinator.sdnn.map { String(format: "%.0f ms", $0) })
                row("HRV (RMSSD)", value: coordinator.rmssd.map { String(format: "%.0f ms", $0) })
                row("Core temp", value: coordinator.temperature.map { String(format: "%.2f °C", $0) })
                row("Sensor quality", value: coordinator.quality.map(describe))
            }

            Section("Sensors") {
                row("Polar H10", value: coordinator.connections.heartRate ? "Connected" : "Waiting…")
                row("CORE", value: coordinator.connections.temperature ? "Connected" : "Waiting…")
                if let rejected = coordinator.relayRejected {
                    Text("CORE rejected the heart-rate relay (\(String(describing: rejected))). Temperature accuracy will be lower; the sensor may need a firmware update.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section("Apple Health") {
                row("Samples written", value: "\(coordinator.samplesWritten)")
                if let error = coordinator.lastWriteError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Text("RMSSD is shown but not written — Apple Health stores only SDNN. The raw beat-to-beat series is saved, so RMSSD stays recomputable.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("CoreVitals")
        // Only Health authorization is deferred to the UI. Bluetooth already started at
        // launch — it must not depend on this, or on a view existing at all.
        .task { await coordinator.requestHealthAuthorization() }
    }

    private func row(_ label: String, value: String?) -> some View {
        LabeledContent(label, value: value ?? "—")
            .monospacedDigit()
    }

    private func describe(_ quality: CoreDataQuality) -> String {
        switch quality {
        case .invalid: "Invalid"
        case .poor: "Poor"
        case .fair: "Fair"
        case .good: "Good"
        case .excellent: "Excellent"
        case .notAvailable: "Unavailable"
        }
    }
}
