import Foundation
import Testing
@testable import CoreVitalsKit

@Test func sdnnOfAPerfectlyRegularHeartIsZero() throws {
    let sdnn = try #require(HRVCalculator.sdnn(intervalsMilliseconds: [1000, 1000, 1000, 1000]))
    #expect(abs(sdnn) < 0.0001)
}

@Test func sdnnUsesTheSampleStandardDeviation() throws {
    // [900, 1000, 1100]: mean 1000, deviations -100/0/+100, sum of squares 20000.
    // Sample SD divides by N-1 = 2 -> sqrt(10000) = 100.
    // (A population SD would divide by 3 and give 81.65 — this test pins the convention.)
    let sdnn = try #require(HRVCalculator.sdnn(intervalsMilliseconds: [900, 1000, 1100]))
    #expect(abs(sdnn - 100.0) < 0.0001)
}

@Test func sdnnNeedsAtLeastTwoIntervals() {
    #expect(HRVCalculator.sdnn(intervalsMilliseconds: []) == nil)
    #expect(HRVCalculator.sdnn(intervalsMilliseconds: [1000]) == nil)
}

@Test func rmssdOfAPerfectlyRegularHeartIsZero() throws {
    let rmssd = try #require(HRVCalculator.rmssd(intervalsMilliseconds: [1000, 1000, 1000]))
    #expect(abs(rmssd) < 0.0001)
}

@Test func rmssdMeasuresSuccessiveDifferences() throws {
    // [1000, 1100, 1000]: successive diffs +100, -100. Mean square 10000 -> sqrt = 100.
    let rmssd = try #require(HRVCalculator.rmssd(intervalsMilliseconds: [1000, 1100, 1000]))
    #expect(abs(rmssd - 100.0) < 0.0001)
}

@Test func rmssdNeedsAtLeastTwoIntervals() {
    #expect(HRVCalculator.rmssd(intervalsMilliseconds: [1000]) == nil)
}

@Test func sdnnAndRmssdDivergeOnAStepChange() throws {
    // A slow drift up: large overall spread (SDNN high) but small beat-to-beat
    // changes (RMSSD low). This is exactly why the two metrics are not interchangeable.
    let drifting = stride(from: 800.0, through: 1200.0, by: 50.0).map { $0 }
    let sdnn = try #require(HRVCalculator.sdnn(intervalsMilliseconds: drifting))
    let rmssd = try #require(HRVCalculator.rmssd(intervalsMilliseconds: drifting))
    #expect(sdnn > rmssd)
}
