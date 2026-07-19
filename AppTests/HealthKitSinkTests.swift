import Foundation
import HealthKit
import Testing
import CoreVitalsKit
@testable import CoreVitals

private let epoch = Date(timeIntervalSinceReferenceDate: 800_000_000)

@Test func mapsHeartRateToBeatsPerMinute() {
    let sample = VitalSample(kind: .heartRate(beatsPerMinute: 62.5), start: epoch, end: epoch + 60)
    let hkSample = HealthKitSink.makeSample(sample)

    #expect(hkSample.quantityType == HKQuantityType(.heartRate))
    let unit = HKUnit.count().unitDivided(by: .minute())
    #expect(abs(hkSample.quantity.doubleValue(for: unit) - 62.5) < 0.0001)
    #expect(hkSample.startDate == epoch)
    #expect(hkSample.endDate == epoch + 60)
}

@Test func tagsHeartRateAsAChestSensor() {
    let sample = VitalSample(kind: .heartRate(beatsPerMinute: 62.5), start: epoch, end: epoch + 60)
    let hkSample = HealthKitSink.makeSample(sample)
    let location = hkSample.metadata?[HKMetadataKeyHeartRateSensorLocation] as? Int
    #expect(location == HKHeartRateSensorLocation.chest.rawValue)
}

@Test func mapsSDNNToMilliseconds() {
    // HealthKit stores SDNN in milliseconds. Writing seconds here would land a
    // 45 ms reading in Health as 45,000 ms and look like a plausible-ish disaster.
    let sample = VitalSample(kind: .heartRateVariabilitySDNN(milliseconds: 45.0), start: epoch, end: epoch + 60)
    let hkSample = HealthKitSink.makeSample(sample)

    #expect(hkSample.quantityType == HKQuantityType(.heartRateVariabilitySDNN))
    #expect(abs(hkSample.quantity.doubleValue(for: .secondUnit(with: .milli)) - 45.0) < 0.0001)
}

@Test func mapsBodyTemperatureToCelsius() {
    let sample = VitalSample(kind: .bodyTemperature(celsius: 37.4, quality: .good), start: epoch, end: epoch + 60)
    let hkSample = HealthKitSink.makeSample(sample)

    #expect(hkSample.quantityType == HKQuantityType(.bodyTemperature))
    #expect(abs(hkSample.quantity.doubleValue(for: .degreeCelsius()) - 37.4) < 0.0001)
}

@Test func recordsTheSensorsQualityAlongsideTheTemperature() {
    let sample = VitalSample(kind: .bodyTemperature(celsius: 37.4, quality: .fair), start: epoch, end: epoch + 60)
    let hkSample = HealthKitSink.makeSample(sample)
    // Preserving the sensor's own confidence makes a reading auditable after the fact.
    #expect(hkSample.metadata?[HealthKitSink.qualityMetadataKey] as? Int == CoreDataQuality.fair.rawValue)
}

@Test func attributesSamplesToTheSensorThatProducedThem() {
    let heartRate = HealthKitSink.makeSample(
        VitalSample(kind: .heartRate(beatsPerMinute: 60), start: epoch, end: epoch + 60)
    )
    let temperature = HealthKitSink.makeSample(
        VitalSample(kind: .bodyTemperature(celsius: 37.0, quality: .good), start: epoch, end: epoch + 60)
    )
    #expect(heartRate.device?.model == "H10")
    #expect(temperature.device?.manufacturer == "greenTEG")
}

@Test func neverMarksSamplesAsUserEntered() {
    let sample = HealthKitSink.makeSample(
        VitalSample(kind: .heartRate(beatsPerMinute: 60), start: epoch, end: epoch + 60)
    )
    #expect(sample.metadata?[HKMetadataKeyWasUserEntered] as? Bool == false)
}

@Test func requestsExactlyTheTypesItWrites() {
    #expect(HealthKitSink.shareTypes.contains(HKQuantityType(.heartRate)))
    #expect(HealthKitSink.shareTypes.contains(HKQuantityType(.heartRateVariabilitySDNN)))
    #expect(HealthKitSink.shareTypes.contains(HKQuantityType(.bodyTemperature)))
    #expect(HealthKitSink.shareTypes.contains(HKSeriesType.heartbeat()))
}
