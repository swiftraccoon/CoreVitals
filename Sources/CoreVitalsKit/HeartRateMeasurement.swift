import Foundation

/// Whether the strap believes it is making electrical contact with skin.
/// Heart rate reported with `.noContact` is not trustworthy.
public enum SensorContact: Equatable, Sendable {
    case notSupported
    case noContact
    case contact
}

/// A decoded Bluetooth SIG Heart Rate Measurement (characteristic 0x2A37).
public struct HeartRateMeasurement: Equatable, Sendable {
    public let beatsPerMinute: Int
    /// Beat-to-beat intervals in milliseconds, oldest first.
    /// The strap transmits these in units of 1/1024 s; they are converted here.
    public let rrIntervalsMilliseconds: [Double]
    public let sensorContact: SensorContact
    public let energyExpendedKilojoules: Int?

    public init?(data: Data) {
        let bytes = [UInt8](data)
        guard let flags = bytes.first else { return nil }

        let heartRateIs16Bit = flags & 0x01 != 0
        let contactDetected = flags & 0x02 != 0
        let contactSupported = flags & 0x04 != 0
        let hasEnergyExpended = flags & 0x08 != 0
        let hasRRIntervals = flags & 0x10 != 0

        var offset = 1

        if heartRateIs16Bit {
            guard let value = Self.readUInt16(bytes, at: offset) else { return nil }
            beatsPerMinute = Int(value)
            offset += 2
        } else {
            guard offset < bytes.count else { return nil }
            beatsPerMinute = Int(bytes[offset])
            offset += 1
        }

        if hasEnergyExpended {
            guard let value = Self.readUInt16(bytes, at: offset) else { return nil }
            energyExpendedKilojoules = Int(value)
            offset += 2
        } else {
            energyExpendedKilojoules = nil
        }

        if hasRRIntervals {
            var intervals: [Double] = []
            while let raw = Self.readUInt16(bytes, at: offset) {
                intervals.append(Double(raw) * 1000.0 / 1024.0)
                offset += 2
            }
            rrIntervalsMilliseconds = intervals
        } else {
            rrIntervalsMilliseconds = []
        }

        if !contactSupported {
            sensorContact = .notSupported
        } else {
            sensorContact = contactDetected ? .contact : .noContact
        }
    }

    private static func readUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 1 < bytes.count else { return nil }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }
}
