import Foundation
import HealthKit
import CoreVitalsKit

/// Writes `VitalSample`s into Apple Health.
///
/// The `VitalSample` -> `HKQuantitySample` mapping is a static pure function so it can be
/// unit-tested without a live `HKHealthStore`; the store interaction itself is verified
/// on device.
public final class HealthKitSink: HealthSink, @unchecked Sendable {
    /// The CORE sensor's own confidence in each reading, preserved so a sample can be
    /// audited later. Custom metadata keys are free-form strings.
    public static let qualityMetadataKey = "CoreVitalsCoreTemperatureQuality"

    public static let shareTypes: Set<HKSampleType> = [
        HKQuantityType(.heartRate),
        HKQuantityType(.heartRateVariabilitySDNN),
        HKQuantityType(.bodyTemperature),
        HKSeriesType.heartbeat()
    ]

    static let polarDevice = HKDevice(
        name: "Polar H10",
        manufacturer: "Polar",
        model: "H10",
        hardwareVersion: nil,
        firmwareVersion: nil,
        softwareVersion: nil,
        localIdentifier: nil,
        udiDeviceIdentifier: nil
    )

    static let coreDevice = HKDevice(
        name: "CORE",
        manufacturer: "greenTEG",
        model: "CORE",
        hardwareVersion: nil,
        firmwareVersion: nil,
        softwareVersion: nil,
        localIdentifier: nil,
        udiDeviceIdentifier: nil
    )

    private let store: HKHealthStore

    public init(store: HKHealthStore = HKHealthStore()) {
        self.store = store
    }

    public func requestAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HealthKitSinkError.healthDataUnavailable
        }
        try await store.requestAuthorization(toShare: Self.shareTypes, read: [])
    }

    public func save(_ samples: [VitalSample]) async throws {
        guard !samples.isEmpty else { return }
        // One batched save per window, not one call per sample: HealthKit writes are
        // transactional and the per-call overhead dominates at this cadence.
        try await store.save(samples.map(Self.makeSample))
    }

    public static func makeSample(_ sample: VitalSample) -> HKQuantitySample {
        switch sample.kind {
        case .heartRate(let beatsPerMinute):
            return HKQuantitySample(
                type: HKQuantityType(.heartRate),
                quantity: HKQuantity(
                    unit: .count().unitDivided(by: .minute()),
                    doubleValue: beatsPerMinute
                ),
                start: sample.start,
                end: sample.end,
                device: polarDevice,
                metadata: [
                    HKMetadataKeyWasUserEntered: false,
                    HKMetadataKeyHeartRateSensorLocation: HKHeartRateSensorLocation.chest.rawValue
                ]
            )

        case .heartRateVariabilitySDNN(let milliseconds):
            return HKQuantitySample(
                type: HKQuantityType(.heartRateVariabilitySDNN),
                quantity: HKQuantity(unit: .secondUnit(with: .milli), doubleValue: milliseconds),
                start: sample.start,
                end: sample.end,
                device: polarDevice,
                metadata: [HKMetadataKeyWasUserEntered: false]
            )

        case .bodyTemperature(let celsius, let quality):
            return HKQuantitySample(
                type: HKQuantityType(.bodyTemperature),
                quantity: HKQuantity(unit: .degreeCelsius(), doubleValue: celsius),
                start: sample.start,
                end: sample.end,
                device: coreDevice,
                metadata: [
                    HKMetadataKeyWasUserEntered: false,
                    HKMetadataKeyBodyTemperatureSensorLocation: HKBodyTemperatureSensorLocation.body.rawValue,
                    qualityMetadataKey: quality.rawValue
                ]
            )
        }
    }
}

public enum HealthKitSinkError: Error {
    case healthDataUnavailable
}
