import Foundation

/// The sensor's own confidence in the current reading (CORE spec V2.2 §3.1.1.5, bits 0-2).
/// Quality is low for the first several minutes after the sensor is applied, while its
/// thermal model converges — writing those readings into Health would be misleading.
public enum CoreDataQuality: Int, Comparable, Sendable {
    case invalid = 0
    case poor = 1
    case fair = 2
    case good = 3
    case excellent = 4
    case notAvailable = 7

    public static func < (lhs: CoreDataQuality, rhs: CoreDataQuality) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Whether the CORE sensor is currently being fed a heart rate (spec V2.2 §3.1.1.5, bits 4-5).
public enum CoreHeartRateState: Int, Sendable {
    case pairingNotSupported = 0
    case notReceivingHeartRate = 1
    case receivingHeartRate = 2
    case notAvailable = 3
}

/// A decoded Core Body Temperature notification (characteristic 0x2101).
public struct CoreTemperatureMeasurement: Equatable, Sendable {
    /// Always normalised to Celsius, whatever unit the sensor used on the wire.
    /// `nil` when the sensor sent the 0x7FFF "data not available" sentinel.
    public let coreTemperatureCelsius: Double?
    public let skinTemperatureCelsius: Double?
    public let dataQuality: CoreDataQuality?
    public let heartRateState: CoreHeartRateState?
    /// The heart rate the CORE sensor itself is currently using, if any.
    public let heartRate: Int?
    /// Heat Strain Index, 0...25.4 (spec V2.2 §3.1.1.7).
    public let heatStrainIndex: Double?

    private static let dataNotAvailable: Int16 = 0x7FFF

    public init?(data: Data) {
        let bytes = [UInt8](data)
        guard let flags = bytes.first else { return nil }

        let hasSkinTemperature = flags & 0x01 != 0
        let hasCoreReserved = flags & 0x02 != 0
        let hasQualityAndState = flags & 0x04 != 0
        let isFahrenheit = flags & 0x08 != 0   // NOT a presence flag
        let hasHeartRate = flags & 0x10 != 0
        let hasHeatStrainIndex = flags & 0x20 != 0

        var offset = 1

        guard let rawCore = Self.readInt16(bytes, at: offset) else { return nil }
        offset += 2
        coreTemperatureCelsius = Self.temperature(rawCore, isFahrenheit: isFahrenheit)

        if hasSkinTemperature {
            guard let rawSkin = Self.readInt16(bytes, at: offset) else { return nil }
            offset += 2
            skinTemperatureCelsius = Self.temperature(rawSkin, isFahrenheit: isFahrenheit)
        } else {
            skinTemperatureCelsius = nil
        }

        // Consumed and discarded. It carries no documented meaning, but it occupies
        // two bytes ahead of every field below it.
        if hasCoreReserved {
            guard Self.readInt16(bytes, at: offset) != nil else { return nil }
            offset += 2
        }

        if hasQualityAndState {
            guard offset < bytes.count else { return nil }
            let byte = bytes[offset]
            offset += 1
            dataQuality = CoreDataQuality(rawValue: Int(byte & 0x07))
            heartRateState = CoreHeartRateState(rawValue: Int((byte >> 4) & 0x03))
        } else {
            dataQuality = nil
            heartRateState = nil
        }

        if hasHeartRate {
            guard offset < bytes.count else { return nil }
            heartRate = Int(bytes[offset])
            offset += 1
        } else {
            heartRate = nil
        }

        if hasHeatStrainIndex {
            guard offset < bytes.count else { return nil }
            heatStrainIndex = Double(bytes[offset]) / 10.0
            offset += 1
        } else {
            heatStrainIndex = nil
        }
    }

    private static func temperature(_ raw: Int16, isFahrenheit: Bool) -> Double? {
        guard raw != dataNotAvailable else { return nil }
        let value = Double(raw) / 100.0
        return isFahrenheit ? (value - 32.0) * 5.0 / 9.0 : value
    }

    private static func readInt16(_ bytes: [UInt8], at offset: Int) -> Int16? {
        guard offset >= 0, offset + 1 < bytes.count else { return nil }
        let unsigned = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        return Int16(bitPattern: unsigned)
    }
}
