import Foundation
import Testing
@testable import CoreVitalsKit

/// A fixed instant on a minute boundary, so window arithmetic is exact.
/// Must be divisible by 60: 800_000_000 is 20 s *past* a minute boundary, which makes
/// the alignment assertions below fail by exactly that 20 s.
private let epoch = Date(timeIntervalSinceReferenceDate: 800_000_040)

private func heartRateValue(_ sample: VitalSample) -> Double? {
    if case .heartRate(let bpm) = sample.kind { return bpm }
    return nil
}

private func sdnnValue(_ sample: VitalSample) -> Double? {
    if case .heartRateVariabilitySDNN(let ms) = sample.kind { return ms }
    return nil
}

private func temperatureValue(_ sample: VitalSample) -> Double? {
    if case .bodyTemperature(let celsius, _) = sample.kind { return celsius }
    return nil
}

@Test func emitsNothingWhileTheWindowIsStillOpen() {
    var aggregator = SampleAggregator()
    let samples = aggregator.ingest(
        beatsPerMinute: 60,
        acceptedRRIntervalsMilliseconds: [1000],
        at: epoch
    )
    #expect(samples.isEmpty)
}

@Test func emitsMeanHeartRateWhenTheWindowCloses() throws {
    var aggregator = SampleAggregator()
    _ = aggregator.ingest(beatsPerMinute: 60, acceptedRRIntervalsMilliseconds: [], at: epoch)
    _ = aggregator.ingest(beatsPerMinute: 80, acceptedRRIntervalsMilliseconds: [], at: epoch + 30)
    // Crossing into the next minute closes the first window.
    let samples = aggregator.ingest(
        beatsPerMinute: 100,
        acceptedRRIntervalsMilliseconds: [],
        at: epoch + 60
    )
    let heartRate = try #require(samples.compactMap(heartRateValue).first)
    #expect(heartRate == 70)   // mean of 60 and 80; the 100 belongs to the next window
}

@Test func windowsAreAlignedToWallClockMinutes() throws {
    var aggregator = SampleAggregator()
    // Start 25 seconds into a minute. The window must still be stamped to the
    // minute boundary, not to first-reading time.
    _ = aggregator.ingest(beatsPerMinute: 60, acceptedRRIntervalsMilliseconds: [], at: epoch + 25)
    let samples = aggregator.ingest(
        beatsPerMinute: 60,
        acceptedRRIntervalsMilliseconds: [],
        at: epoch + 61
    )
    let sample = try #require(samples.first)
    #expect(sample.start == epoch)
    #expect(sample.end == epoch + 60)
}

@Test func emitsSDNNOnceEnoughBeatsHaveArrived() throws {
    var aggregator = SampleAggregator()
    // 40 alternating intervals, comfortably over the 30-beat floor.
    for index in 0..<40 {
        let interval = index.isMultiple(of: 2) ? 900.0 : 1100.0
        _ = aggregator.ingest(
            beatsPerMinute: 60,
            acceptedRRIntervalsMilliseconds: [interval],
            at: epoch + Double(index)
        )
    }
    let samples = aggregator.flush(asOf: epoch + 60)
    let sdnn = try #require(samples.compactMap(sdnnValue).first)
    #expect(sdnn > 90 && sdnn < 110)   // alternating +/-100 ms about a 1000 ms mean
}

@Test func suppressesSDNNWhenTooFewBeatsSurvivedFiltering() {
    var aggregator = SampleAggregator()
    // Only 5 beats — below the 30-beat floor. An SDNN from this would be noise.
    for index in 0..<5 {
        _ = aggregator.ingest(
            beatsPerMinute: 60,
            acceptedRRIntervalsMilliseconds: [1000],
            at: epoch + Double(index)
        )
    }
    let samples = aggregator.flush(asOf: epoch + 60)
    #expect(samples.compactMap(sdnnValue).isEmpty)
    // ...but the heart rate still gets through.
    #expect(!samples.compactMap(heartRateValue).isEmpty)
}

@Test func emitsMeanTemperatureForGoodQualityReadings() throws {
    var aggregator = SampleAggregator()
    let good = CoreTemperatureMeasurement(data: Data([0x05, 0x79, 0x0E, 0xF8, 0x0C, 0x23]))!
    _ = aggregator.ingest(temperature: good, at: epoch)
    _ = aggregator.ingest(temperature: good, at: epoch + 10)
    let samples = aggregator.flush(asOf: epoch + 60)
    let temperature = try #require(samples.compactMap(temperatureValue).first)
    #expect(abs(temperature - 37.05) < 0.0001)
}

@Test func discardsTemperatureBelowTheQualityFloor() {
    var aggregator = SampleAggregator()
    // Quality byte 0x21 -> quality bits 0b001 = poor, below the .fair floor.
    // The CORE sensor reports poor quality for several minutes after it is applied.
    let poor = CoreTemperatureMeasurement(data: Data([0x05, 0x79, 0x0E, 0xF8, 0x0C, 0x21]))!
    _ = aggregator.ingest(temperature: poor, at: epoch)
    let samples = aggregator.flush(asOf: epoch + 60)
    #expect(samples.compactMap(temperatureValue).isEmpty)
}

@Test func discardsTemperatureWhenTheSensorReportsNoReading() {
    var aggregator = SampleAggregator()
    // 0x7FFF sentinel with a good quality byte: quality is fine, the value is absent.
    let absent = CoreTemperatureMeasurement(data: Data([0x04, 0xFF, 0x7F, 0x23]))!
    _ = aggregator.ingest(temperature: absent, at: epoch)
    let samples = aggregator.flush(asOf: epoch + 60)
    #expect(samples.compactMap(temperatureValue).isEmpty)
}

@Test func flushClosesTheOpenWindowAndLeavesNothingBehind() {
    var aggregator = SampleAggregator()
    _ = aggregator.ingest(beatsPerMinute: 60, acceptedRRIntervalsMilliseconds: [], at: epoch)
    #expect(!aggregator.flush(asOf: epoch + 30).isEmpty)
    // A second flush has nothing left to emit.
    #expect(aggregator.flush(asOf: epoch + 30).isEmpty)
}

@Test func doesNotReopenAMinuteItHasAlreadyEmitted() {
    var aggregator = SampleAggregator()
    let good = CoreTemperatureMeasurement(data: Data([0x05, 0x79, 0x0E, 0xF8, 0x0C, 0x23]))!

    _ = aggregator.ingest(beatsPerMinute: 60, acceptedRRIntervalsMilliseconds: [], at: epoch)
    _ = aggregator.ingest(temperature: good, at: epoch + 10)

    // The heart rate strap drops 20 s into the minute, so the window is flushed early.
    let flushed = aggregator.flush(asOf: epoch + 20)
    #expect(flushed.count == 2)   // heart rate + temperature, stamped [epoch, epoch+60]

    // The CORE sensor is on a separate strap and keeps streaming through the same minute.
    // Re-opening that minute would emit a SECOND temperature sample covering the identical
    // span, and Health would show two overlapping values for one minute.
    let after = aggregator.ingest(temperature: good, at: epoch + 30)
    #expect(after.isEmpty)

    // The next minute is untouched by any of this and behaves normally.
    let next = aggregator.ingest(temperature: good, at: epoch + 60)
    #expect(next.isEmpty)
    #expect(aggregator.flush(asOf: epoch + 90).count == 1)
}

@Test func skippedMinutesDoNotEmitEmptySamples() {
    var aggregator = SampleAggregator()
    _ = aggregator.ingest(beatsPerMinute: 60, acceptedRRIntervalsMilliseconds: [], at: epoch)
    // Sensor drops out for an hour, then comes back. Exactly one window closes —
    // the one with data. No fabricated samples for the silent hour.
    let samples = aggregator.ingest(
        beatsPerMinute: 60,
        acceptedRRIntervalsMilliseconds: [],
        at: epoch + 3600
    )
    #expect(samples.count == 1)
    #expect(samples[0].start == epoch)
}
