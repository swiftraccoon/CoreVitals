import Foundation

/// Bluetooth identifiers for the two sensors, as plain strings.
///
/// These are strings rather than `CBUUID` on purpose: `CoreVitalsKit` must not
/// import CoreBluetooth, so that the whole module builds and tests on macOS.
/// The app target converts these to `CBUUID` at the boundary.
public enum SensorUUIDs {
    /// Bluetooth SIG Heart Rate Service.
    public static let heartRateService = "180D"
    /// Bluetooth SIG Heart Rate Measurement characteristic.
    public static let heartRateMeasurement = "2A37"

    /// Bluetooth SIG Health Thermometer Service. The CORE sensor advertises this
    /// standard 16-bit service — not its proprietary 128-bit temperature service, which
    /// exists only in the GATT database after connecting. Discovery descriptors must
    /// therefore match on this one.
    public static let healthThermometerService = "1809"

    /// greenTEG Core Body Temperature Service (spec V2.2 §2).
    public static let coreBodyTemperatureService = "00002100-5B1E-4347-B07C-97B514DAE121"
    /// Core Body Temperature characteristic — notify (spec V2.2 §3.1.1).
    public static let coreBodyTemperatureCharacteristic = "00002101-5B1E-4347-B07C-97B514DAE121"
    /// CoreTemp Control Point — write + indicate (spec V2.2 §3.2.1).
    public static let coreTempControlPoint = "00002102-5B1E-4347-B07C-97B514DAE121"
}
