import Foundation

/// One measurement destined for Apple Health, described without any HealthKit types
/// so that the whole pipeline stays testable off-device.
public struct VitalSample: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heartRate(beatsPerMinute: Double)
        case heartRateVariabilitySDNN(milliseconds: Double)
        case bodyTemperature(celsius: Double, quality: CoreDataQuality)
    }

    public let kind: Kind
    public let start: Date
    public let end: Date

    public init(kind: Kind, start: Date, end: Date) {
        self.kind = kind
        self.start = start
        self.end = end
    }
}

/// The write side of Apple Health. The app implements this over `HKHealthStore`;
/// tests implement it over an array.
public protocol HealthSink: Sendable {
    func requestAuthorization() async throws
    func save(_ samples: [VitalSample]) async throws
}
