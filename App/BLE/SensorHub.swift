import CoreBluetooth
import Foundation
import os
import CoreVitalsKit

/// Owns the CoreBluetooth central and both peripherals.
///
/// Deliberately dumb: it parses nothing beyond handing bytes to `CoreVitalsKit` and makes
/// no decisions about what is worth recording. All of that lives in testable pure code.
final class SensorHub: NSObject {
    struct Connections: Equatable {
        var heartRate = false
        var temperature = false
    }

    private static let restoreIdentifier = AppIdentity.subsystem + ".central"

    private let heartRateServiceUUID = CBUUID(string: SensorUUIDs.heartRateService)
    private let heartRateCharacteristicUUID = CBUUID(string: SensorUUIDs.heartRateMeasurement)
    private let coreServiceUUID = CBUUID(string: SensorUUIDs.coreBodyTemperatureService)
    private let coreCharacteristicUUID = CBUUID(string: SensorUUIDs.coreBodyTemperatureCharacteristic)
    private let coreControlPointUUID = CBUUID(string: SensorUUIDs.coreTempControlPoint)

    private let logger = Logger(subsystem: AppIdentity.subsystem, category: "BLE")
    private var central: CBCentralManager!
    private var controlPointCharacteristic: CBCharacteristic?
    private var corePeripheral: CBPeripheral?
    private var connections = Connections() {
        didSet {
            guard connections != oldValue else { return }
            onConnectionChange?(connections)
        }
    }

    /// Relays the H10's heart rate to the CORE sensor, improving its accuracy.
    let controlPoint = CoreTempControlPoint()

    var onHeartRate: ((HeartRateMeasurement, Date) -> Void)?
    var onTemperature: ((CoreTemperatureMeasurement, Date) -> Void)?
    var onHeartRateDisconnected: ((Date) -> Void)?
    var onConnectionChange: ((Connections) -> Void)?
    var onControlPointResult: ((CoreTempControlPoint.ResultCode?) -> Void)?

    /// The AccessorySetupKit-paired sensors we should hold connections to.
    private var pairedIdentifiers: [UUID] = []

    override init() {
        super.init()
        controlPoint.write = { [weak self] data in
            self?.writeControlPoint(data)
        }
        controlPoint.onResult = { [weak self] result in
            self?.onControlPointResult?(result)
        }
    }

    /// Creates the central manager. MUST be called synchronously during app launch, not
    /// from a view's `.task`: on a background relaunch no view is ever created, so a
    /// manager built there is never rebuilt, and `willRestoreState` is never delivered.
    func start(identifiers: [UUID]) {
        pairedIdentifiers = identifiers
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier]
        )
    }

    /// Call when the paired set changes (the user finishes the picker).
    func connect(identifiers: [UUID]) {
        pairedIdentifiers = identifiers
        guard let central, central.state == .poweredOn else { return }
        connectPairedPeripherals()
    }

    private func writeControlPoint(_ data: Data) {
        guard let corePeripheral, let controlPointCharacteristic else { return }
        corePeripheral.writeValue(data, for: controlPointCharacteristic, type: .withResponse)
    }

    // MARK: - Peripheral tracking

    /// Peripherals we hold a `connect()` for. Retained so ARC does not release them —
    /// CoreBluetooth does not retain peripherals on your behalf, and a released
    /// peripheral silently stops delivering callbacks.
    private var tracked: [UUID: CBPeripheral] = [:]

    /// Reconnects to exactly the sensors the user paired through AccessorySetupKit.
    /// There is no scan anywhere in this app: ASK already told us the identifiers.
    ///
    /// Only ever called with the central poweredOn. Also sweeps peripherals adopted
    /// during state restoration: those arrive before poweredOn, when no command may be
    /// issued, and they may predate the ASK event that repopulates `pairedIdentifiers`.
    private func connectPairedPeripherals() {
        for peripheral in central.retrievePeripherals(withIdentifiers: pairedIdentifiers)
        where tracked[peripheral.identifier] == nil {
            peripheral.delegate = self
            tracked[peripheral.identifier] = peripheral
        }

        for peripheral in tracked.values {
            if peripheral.state == .connected {
                // Restored already-connected: rebuild the delegate pipeline.
                peripheral.discoverServices([heartRateServiceUUID, coreServiceUUID])
            } else {
                central.connect(peripheral, options: nil)
            }
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension SensorHub: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            logger.notice("Central not powered on: \(String(describing: central.state.rawValue))")
            return
        }
        connectPairedPeripherals()
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        logger.notice("Restored \(restored.count) peripheral(s) after relaunch")
        // Track only — no radio commands here. Restoration is delivered BEFORE the
        // central reaches poweredOn, and CoreBluetooth rejects commands issued in that
        // window ("API MISUSE: can only accept this command while in the powered on
        // state"). `centralManagerDidUpdateState` reconnects everything tracked.
        for peripheral in restored {
            peripheral.delegate = self
            tracked[peripheral.identifier] = peripheral
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        logger.notice("Connected to \(peripheral.name ?? "unnamed")")
        peripheral.discoverServices([heartRateServiceUUID, coreServiceUUID])
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        logger.notice("Disconnected \(peripheral.name ?? "unnamed"): \(error?.localizedDescription ?? "clean")")

        if peripheral.identifier == corePeripheral?.identifier {
            connections.temperature = false
            controlPointCharacteristic = nil
            controlPoint.reset()
        } else {
            connections.heartRate = false
            onHeartRateDisconnected?(Date())
            // The CORE sensor is still holding the last heart rate we gave it. Clear it,
            // rather than letting it estimate temperature from a heart rate that is
            // now minutes stale.
            controlPoint.disableExternalHeartRate(now: Date())
        }

        // The line that makes this app continuous. A pending connect never times out;
        // iOS fires it the moment the strap is back in range, app suspended or not.
        central.connect(peripheral, options: nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        logger.error("Failed to connect: \(error?.localizedDescription ?? "unknown")")
        central.connect(peripheral, options: nil)
    }
}

// MARK: - CBPeripheralDelegate

extension SensorHub: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            switch service.uuid {
            case heartRateServiceUUID:
                peripheral.discoverCharacteristics([heartRateCharacteristicUUID], for: service)
            case coreServiceUUID:
                corePeripheral = peripheral
                peripheral.discoverCharacteristics(
                    [coreCharacteristicUUID, coreControlPointUUID],
                    for: service
                )
            default:
                break
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case heartRateCharacteristicUUID:
                peripheral.setNotifyValue(true, for: characteristic)
                connections.heartRate = true

            case coreCharacteristicUUID:
                peripheral.setNotifyValue(true, for: characteristic)
                connections.temperature = true

            case coreControlPointUUID:
                controlPointCharacteristic = characteristic
                // The spec requires the control point's CCCD be configured for indication
                // before any command is written. CoreBluetooth picks notify vs indicate
                // from the characteristic's own properties, so this one call is enough.
                peripheral.setNotifyValue(true, for: characteristic)

            default:
                break
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let data = characteristic.value else { return }
        let now = Date()

        switch characteristic.uuid {
        case heartRateCharacteristicUUID:
            guard let measurement = HeartRateMeasurement(data: data) else {
                logger.error("Unparseable heart rate packet: \(data.count) bytes")
                return
            }
            onHeartRate?(measurement, now)

            // Relay to the CORE sensor — but only a heart rate the strap vouches for.
            // A strap that has ridden up the chest still reports a number, and the CORE
            // sensor would hold that number and fold it into the temperature estimate it
            // is feeding us (spec §3.2.1.10). Filtering bad heart rate out of Health while
            // quietly feeding it to the sensor whose output we *do* write to Health would
            // be pure theatre. When contact is lost, clear the sensor's heart rate instead.
            if measurement.sensorContact == .noContact {
                controlPoint.disableExternalHeartRate(now: now)
            } else {
                controlPoint.forwardHeartRate(measurement.beatsPerMinute, now: now)
            }

        case coreCharacteristicUUID:
            guard let measurement = CoreTemperatureMeasurement(data: data) else {
                logger.error("Unparseable temperature packet: \(data.count) bytes")
                return
            }
            onTemperature?(measurement, now)

        case coreControlPointUUID:
            // The sensor has answered the previous command. The result code matters:
            // OpCode 0x13 only exists as of CORE spec V2.2, so older firmware replies
            // "Op Code not supported" — and an app that assumes success relays forever
            // into a void while believing it is improving temperature accuracy.
            controlPoint.didReceiveIndication(data, now: now)

        default:
            break
        }
    }
}
