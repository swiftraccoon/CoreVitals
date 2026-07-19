import AccessorySetupKit
import CoreBluetooth
import SwiftUI
import os
import CoreVitalsKit

/// Owns the AccessorySetupKit session: the system-provided pairing flow, and the source of
/// truth for which sensors this app is allowed to talk to.
///
/// Pairing through ASK — rather than scanning with CoreBluetooth — is what keeps the app
/// eligible for Bluetooth state-restoration relaunch on iOS 26 and later (Apple TN3115).
@MainActor
@Observable
final class AccessoryStore {
    private let session = ASAccessorySession()
    private let logger = Logger(subsystem: AppIdentity.subsystem, category: "Accessories")

    private(set) var accessories: [ASAccessory] = []

    /// Fired whenever the paired set changes, with the current Bluetooth identifiers.
    ///
    /// This callback — not the picker's dismissal — is the correct trigger for
    /// connecting. `showPicker(for:)` returns when the sheet goes away, but the
    /// `.accessoryAdded` event that actually populates `accessories` arrives *after*
    /// that. Connecting on dismissal therefore races an empty identifier list, and
    /// nothing else ever retried — the field symptom is a freshly paired sensor that
    /// streams no data until the app is relaunched.
    var onAccessoriesChanged: (([UUID]) -> Void)?

    /// The `CBPeripheral.identifier`s of the paired sensors. `SensorHub` reconnects straight
    /// to these — it never scans.
    var bluetoothIdentifiers: [UUID] {
        accessories.compactMap(\.bluetoothIdentifier)
    }

    var isPaired: Bool { !accessories.isEmpty }

    /// Call once at process launch, before anything else touches Bluetooth.
    func activate() {
        session.activate(on: .main) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    /// Presents Apple's accessory picker, filtered to just these two sensors.
    func presentPicker() async throws {
        let polar = ASPickerDisplayItem(
            name: "Polar H10",
            productImage: UIImage(systemName: "heart.fill") ?? UIImage(),
            descriptor: {
                let descriptor = ASDiscoveryDescriptor()
                descriptor.bluetoothServiceUUID = CBUUID(string: SensorUUIDs.heartRateService)
                return descriptor
            }()
        )

        // The picker matches descriptors against the ADVERTISEMENT, not the GATT
        // database. The CORE advertises the standard Health Thermometer service in its
        // primary packet (verified by radio capture; its proprietary 2100 service only
        // appears in the scan response), so the service item matches on 1809. The
        // name-substring item is a deliberately independent matching path: the sensor
        // advertises as "CORE XX:XX", and if a beta's service matching misbehaves,
        // name matching still surfaces it.
        let core = ASPickerDisplayItem(
            name: "CORE",
            productImage: UIImage(systemName: "thermometer.medium") ?? UIImage(),
            descriptor: {
                let descriptor = ASDiscoveryDescriptor()
                descriptor.bluetoothServiceUUID = CBUUID(
                    string: SensorUUIDs.healthThermometerService
                )
                return descriptor
            }()
        )

        let coreByCompany = ASPickerDisplayItem(
            name: "CORE",
            productImage: UIImage(systemName: "thermometer.medium") ?? UIImage(),
            descriptor: {
                let descriptor = ASDiscoveryDescriptor()
                // greenTEG's Bluetooth SIG company identifier, read off the sensor's
                // own manufacturer data (leading bytes F6 0B, little-endian). This
                // matches on the manufacturer-data field — an independent vector from
                // service-UUID matching. A bare name-substring descriptor is not an
                // option: the picker fatals with "must include
                // bluetoothCompanyIdentifier or bluetoothServiceUUID when using
                // bluetoothNameSubstring".
                descriptor.bluetoothCompanyIdentifier = ASBluetoothCompanyIdentifier(rawValue: 0x0BF6)
                return descriptor
            }()
        )

        try await session.showPicker(for: [polar, core, coreByCompany])
    }

    private func handle(_ event: ASAccessoryEvent) {
        switch event.eventType {
        case .activated, .accessoryAdded, .accessoryRemoved, .accessoryChanged:
            accessories = session.accessories
            logger.notice("Paired accessories: \(self.accessories.map(\.displayName).joined(separator: ", "))")
            onAccessoriesChanged?(bluetoothIdentifiers)
        case .invalidated:
            accessories = []
            onAccessoriesChanged?([])
        default:
            break
        }
    }
}
