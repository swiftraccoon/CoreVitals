import Foundation
import Testing
@testable import CoreVitalsKit

@Test func parsesUInt8HeartRateWithNoOptionalFields() throws {
    // flags 0x00: UInt8 HR, no contact support, no energy, no RR.
    let measurement = try #require(HeartRateMeasurement(data: Data([0x00, 0x3C])))
    #expect(measurement.beatsPerMinute == 60)
    #expect(measurement.rrIntervalsMilliseconds.isEmpty)
    #expect(measurement.energyExpendedKilojoules == nil)
    #expect(measurement.sensorContact == .notSupported)
}

@Test func parsesUInt16HeartRate() throws {
    // flags 0x01: UInt16 HR. 200 bpm = 0x00C8, little-endian.
    let measurement = try #require(HeartRateMeasurement(data: Data([0x01, 0xC8, 0x00])))
    #expect(measurement.beatsPerMinute == 200)
}

@Test func parsesSingleRRInterval() throws {
    // flags 0x10: RR present. Raw 1024 (0x0400 LE) = exactly 1000 ms.
    let measurement = try #require(HeartRateMeasurement(data: Data([0x10, 0x3C, 0x00, 0x04])))
    #expect(measurement.rrIntervalsMilliseconds == [1000.0])
}

@Test func parsesMultipleRRIntervalsInOneNotification() throws {
    // Raw 1024 -> 1000 ms; raw 1010 (0x03F2 LE) -> 1010 * 1000/1024 = 986.328125 ms.
    let data = Data([0x10, 0x3C, 0x00, 0x04, 0xF2, 0x03])
    let measurement = try #require(HeartRateMeasurement(data: data))
    #expect(measurement.rrIntervalsMilliseconds.count == 2)
    #expect(measurement.rrIntervalsMilliseconds[0] == 1000.0)
    #expect(abs(measurement.rrIntervalsMilliseconds[1] - 986.328125) < 0.0001)
}

@Test func parsesEnergyExpendedAheadOfRRIntervals() throws {
    // flags 0x19 = UInt16 HR + energy + RR. This is the offset-arithmetic trap:
    // energy must be consumed before RR parsing begins.
    // HR 60 (0x003C LE), energy 500 kJ (0x01F4 LE), RR 1024 (0x0400 LE).
    let data = Data([0x19, 0x3C, 0x00, 0xF4, 0x01, 0x00, 0x04])
    let measurement = try #require(HeartRateMeasurement(data: data))
    #expect(measurement.beatsPerMinute == 60)
    #expect(measurement.energyExpendedKilojoules == 500)
    #expect(measurement.rrIntervalsMilliseconds == [1000.0])
}

@Test func reportsSensorContactDetected() throws {
    // flags 0x06: bit 2 (supported) + bit 1 (detected).
    let measurement = try #require(HeartRateMeasurement(data: Data([0x06, 0x3C])))
    #expect(measurement.sensorContact == .contact)
}

@Test func reportsSensorContactLost() throws {
    // flags 0x04: bit 2 (supported), bit 1 clear (not detected).
    let measurement = try #require(HeartRateMeasurement(data: Data([0x04, 0x3C])))
    #expect(measurement.sensorContact == .noContact)
}

@Test func rejectsEmptyData() {
    #expect(HeartRateMeasurement(data: Data()) == nil)
}

@Test func rejectsTruncatedPacket() {
    // Claims a UInt16 HR but supplies only one byte for it.
    #expect(HeartRateMeasurement(data: Data([0x01, 0xC8])) == nil)
}

@Test func ignoresTrailingOddByteInRRSection() throws {
    // A stray odd byte cannot form a UInt16; drop it rather than reading out of bounds.
    let data = Data([0x10, 0x3C, 0x00, 0x04, 0xFF])
    let measurement = try #require(HeartRateMeasurement(data: data))
    #expect(measurement.rrIntervalsMilliseconds == [1000.0])
}
