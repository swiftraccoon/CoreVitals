import Testing
@testable import CoreVitalsKit

@Test func acceptsPlausibleIntervals() {
    var filter = RRIntervalFilter()
    #expect(filter.accept(1000) == .accepted)
    #expect(filter.accept(1010) == .accepted)
    #expect(filter.accept(990) == .accepted)
}

@Test func rejectsImplausiblyShortInterval() {
    var filter = RRIntervalFilter()
    // 200 ms would be 300 bpm.
    #expect(filter.accept(200) == .rejectedOutOfRange)
}

@Test func rejectsImplausiblyLongInterval() {
    var filter = RRIntervalFilter()
    // 2500 ms would be 24 bpm.
    #expect(filter.accept(2500) == .rejectedOutOfRange)
}

@Test func rejectsDroppedBeatThatDoublesTheInterval() {
    var filter = RRIntervalFilter()
    for _ in 0..<5 { _ = filter.accept(1000) }
    // A missed beat merges two intervals into one ~2x interval. It is inside the
    // physiological range, so only the deviation gate can catch it.
    #expect(filter.accept(2000) == .rejectedDeviation)
}

@Test func rejectsExtraBeatThatHalvesTheInterval() {
    var filter = RRIntervalFilter()
    for _ in 0..<5 { _ = filter.accept(1000) }
    #expect(filter.accept(500) == .rejectedDeviation)
}

@Test func acceptsIntervalAtTheEdgeOfTheDeviationBand() {
    var filter = RRIntervalFilter()
    for _ in 0..<5 { _ = filter.accept(1000) }
    // Exactly 20% away — inside the band, since the gate is a strict `>`.
    #expect(filter.accept(1200) == .accepted)
    #expect(filter.accept(801) == .accepted)
}

@Test func aRejectedBeatDoesNotPoisonTheReference() {
    var filter = RRIntervalFilter()
    for _ in 0..<5 { _ = filter.accept(1000) }
    #expect(filter.accept(2000) == .rejectedDeviation)
    // This is the whole point of a median-of-accepted reference: the good beat
    // following an artifact must still be accepted.
    #expect(filter.accept(1000) == .accepted)
}

@Test func toleratesGradualDriftAcrossManyBeats() {
    var filter = RRIntervalFilter()
    // Heart rate ramping up over a warm-up: each step is small, so all are accepted,
    // and the reference median tracks the drift.
    var interval = 1000.0
    while interval > 600 {
        #expect(filter.accept(interval) == .accepted)
        interval -= 20
    }
}

@Test func doesNotDeadlockWhenHeartRateJumpsFasterThanTheDeviationBand() {
    var filter = RRIntervalFilter()
    // Resting at 120 bpm (500 ms), then a sprint start drives it past 150 bpm.
    for _ in 0..<5 { _ = filter.accept(500) }

    // Without a regime-change escape, the median pins at 500: every one of these is
    // >20% away, every one is rejected, and because rejections never update the
    // reference, NOTHING is ever accepted again for the whole work interval — SDNN
    // silently goes blank exactly when the user is training hardest.
    let ramp = [380.0, 370.0, 365.0, 360.0, 355.0, 350.0]
    let outcomes = ramp.map { filter.accept($0) }

    #expect(outcomes.contains(.accepted))
    // A couple of beats are lost while the filter decides this is real; the rest track.
    #expect(outcomes.suffix(3).allSatisfy { $0 == .accepted })
}

@Test func stillTracksOnceTheNewHeartRateRegimeIsAdopted() {
    var filter = RRIntervalFilter()
    for _ in 0..<5 { _ = filter.accept(500) }
    for interval in [380.0, 370.0, 365.0] { _ = filter.accept(interval) }
    // The reference has moved to the new regime, so beats near it are accepted...
    #expect(filter.accept(360) == .accepted)
    // ...and a genuine artifact against the NEW reference is still caught.
    #expect(filter.accept(720) == .rejectedDeviation)
}

@Test func anIncoherentBurstOfArtifactsIsNotMistakenForARegimeChange() {
    var filter = RRIntervalFilter()
    for _ in 0..<5 { _ = filter.accept(1000) }
    // Three wild, mutually inconsistent intervals. A run-length counter alone would
    // read this as "the heart moved"; requiring the run to agree with itself does not.
    #expect(filter.accept(400) == .rejectedDeviation)
    #expect(filter.accept(1900) == .rejectedDeviation)
    #expect(filter.accept(500) == .rejectedDeviation)
    // The reference survived, so a normal beat is still accepted.
    #expect(filter.accept(1000) == .accepted)
}

@Test func firstIntervalIsAcceptedWithNoReference() {
    var filter = RRIntervalFilter()
    #expect(filter.accept(650) == .accepted)
}

@Test func resetClearsTheReference() {
    var filter = RRIntervalFilter()
    for _ in 0..<5 { _ = filter.accept(1000) }
    filter.reset()
    // Without the reference, 500 ms is plausible again on its own terms.
    #expect(filter.accept(500) == .accepted)
}
