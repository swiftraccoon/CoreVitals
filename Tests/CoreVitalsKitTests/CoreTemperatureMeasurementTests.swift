import Foundation
import Testing
@testable import CoreVitalsKit

@Test func parsesMandatoryCoreTemperatureOnly() throws {
    // flags 0x00, core temp 3705 (0x0E79 LE) = 37.05 C.
    let measurement = try #require(CoreTemperatureMeasurement(data: Data([0x00, 0x79, 0x0E])))
    #expect(measurement.coreTemperatureCelsius == 37.05)
    #expect(measurement.skinTemperatureCelsius == nil)
    #expect(measurement.dataQuality == nil)
    #expect(measurement.heatStrainIndex == nil)
}

@Test func treatsSentinelAsDataNotAvailable() throws {
    // 0x7FFF means "no valid reading". It must never surface as 327.67 C.
    let measurement = try #require(CoreTemperatureMeasurement(data: Data([0x00, 0xFF, 0x7F])))
    #expect(measurement.coreTemperatureCelsius == nil)
}

@Test func convertsFahrenheitPayloadToCelsius() throws {
    // flags 0x08 sets bit 3 = Fahrenheit. 9869 (0x268D LE) = 98.69 F = 37.05 C.
    let measurement = try #require(CoreTemperatureMeasurement(data: Data([0x08, 0x8D, 0x26])))
    let celsius = try #require(measurement.coreTemperatureCelsius)
    #expect(abs(celsius - 37.05) < 0.0001)
}

@Test func parsesSkinTemperatureAndQuality() throws {
    // flags 0x05 = bit 0 (skin) + bit 2 (quality/state).
    // core 3705, skin 3320 (0x0CF8 LE) = 33.20 C.
    // quality byte 0x23 = quality bits 0-2 -> 0b011 (good), state bits 4-5 -> 0b10 (receiving HR).
    let data = Data([0x05, 0x79, 0x0E, 0xF8, 0x0C, 0x23])
    let measurement = try #require(CoreTemperatureMeasurement(data: data))
    #expect(measurement.coreTemperatureCelsius == 37.05)
    #expect(measurement.skinTemperatureCelsius == 33.20)
    #expect(measurement.dataQuality == .good)
    #expect(measurement.heartRateState == .receivingHeartRate)
}

@Test func parsesFullyPopulatedPacket() throws {
    // flags 0x37 = 0b0011_0111: skin, coreReserved, quality, °C, heart rate, heat strain index.
    // The coreReserved field (0x0000) sits between skin temp and the quality byte; if it is
    // not consumed, every field after it is misread.
    let data = Data([0x37, 0x79, 0x0E, 0xF8, 0x0C, 0x00, 0x00, 0x23, 0x48, 0x2A])
    let measurement = try #require(CoreTemperatureMeasurement(data: data))
    #expect(measurement.coreTemperatureCelsius == 37.05)
    #expect(measurement.skinTemperatureCelsius == 33.20)
    #expect(measurement.dataQuality == .good)
    #expect(measurement.heartRate == 72)          // 0x48
    #expect(measurement.heatStrainIndex == 4.2)   // 0x2A = 42, in units of 0.1
}

@Test func parsesNegativeSkinTemperature() throws {
    // Skin temperature genuinely goes below 0 °C outdoors, and the spec types these
    // fields as SINT16. Without this vector every temperature in the suite is positive,
    // so a parser that read UInt16 instead of Int16 would pass all of them — the exact
    // silent-wrong-data bug this parser exists to prevent.
    // flags 0x01 = skin present, °C. skin -500 (-5.00 °C) = 0xFE0C, little-endian 0x0C 0xFE.
    let measurement = try #require(CoreTemperatureMeasurement(data: Data([0x01, 0x79, 0x0E, 0x0C, 0xFE])))
    #expect(measurement.coreTemperatureCelsius == 37.05)
    #expect(measurement.skinTemperatureCelsius == -5.00)
}

@Test func treatsSentinelAsUnavailableEvenInFahrenheitMode() throws {
    // The sentinel must be checked *before* the unit conversion. A parser that converts
    // first would turn 0x7FFF into (327.67 - 32) * 5/9 = 164.26 °C and write it to Health.
    let measurement = try #require(CoreTemperatureMeasurement(data: Data([0x08, 0xFF, 0x7F])))
    #expect(measurement.coreTemperatureCelsius == nil)
}

@Test func dataQualityIsOrdered() {
    // The aggregator gates on `>= .fair`, so the ordering has to be real.
    #expect(CoreDataQuality.poor < CoreDataQuality.fair)
    #expect(CoreDataQuality.fair < CoreDataQuality.good)
    #expect(CoreDataQuality.good < CoreDataQuality.excellent)
}

@Test func rejectsPacketTooShortForMandatoryTemperature() {
    #expect(CoreTemperatureMeasurement(data: Data([0x00, 0x79])) == nil)
    #expect(CoreTemperatureMeasurement(data: Data()) == nil)
}

@Test func rejectsPacketThatPromisesFieldsItDoesNotCarry() {
    // Flags claim a skin temperature, but the payload ends after the core temperature.
    #expect(CoreTemperatureMeasurement(data: Data([0x01, 0x79, 0x0E])) == nil)
}
