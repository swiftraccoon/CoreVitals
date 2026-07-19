import Foundation
import Testing
@testable import CoreVitalsKit

private let epoch = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// Captures what would have gone out over BLE.
private final class WriteRecorder {
    private(set) var writes: [Data] = []
    func record(_ data: Data) { writes.append(data) }
}

private func makeControlPoint() -> (CoreTempControlPoint, WriteRecorder) {
    let recorder = WriteRecorder()
    let controlPoint = CoreTempControlPoint()
    controlPoint.write = { data in recorder.record(data) }
    return (controlPoint, recorder)
}

/// A "Success" indication: response op code 0x80, request op code 0x13, result 0x01.
private let successIndication = Data([0x80, 0x13, 0x01])

@Test func writesOpCode13WithTheHeartRate() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(168, now: epoch)
    // Spec example: 168 bpm is sent as 0xA8.
    #expect(recorder.writes == [Data([0x13, 0xA8])])
}

@Test func doesNotSendASecondCommandWhileOneIsInFlight() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(60, now: epoch)
    // The sensor has not indicated yet, and the throttle has not elapsed.
    controlPoint.forwardHeartRate(61, now: epoch + 6)
    #expect(recorder.writes.count == 1)
}

@Test func sendsAgainOnceTheSensorIndicatesAndTheThrottleElapses() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(60, now: epoch)
    controlPoint.didReceiveIndication(successIndication, now: epoch + 1)
    controlPoint.forwardHeartRate(65, now: epoch + 6)
    #expect(recorder.writes.count == 2)
    #expect(recorder.writes[1] == Data([0x13, 0x41]))   // 65 = 0x41
}

@Test func throttlesToAtMostOneWritePerFiveSeconds() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(60, now: epoch)
    controlPoint.didReceiveIndication(successIndication, now: epoch + 1)
    // Only 2 s since the last write: too soon, even though nothing is in flight.
    controlPoint.forwardHeartRate(61, now: epoch + 2)
    #expect(recorder.writes.count == 1)
}

@Test func refreshesWellInsideTheFifteenSecondStalenessLimit() {
    let (controlPoint, recorder) = makeControlPoint()
    var now = epoch
    for _ in 0..<3 {
        controlPoint.forwardHeartRate(60, now: now)
        controlPoint.didReceiveIndication(successIndication, now: now + 0.1)
        now += 5
    }
    // 3 writes in 10 s — the sensor never goes 15 s without a refresh.
    #expect(recorder.writes.count == 3)
}

@Test func recoversFromALostIndicationRatherThanWedgingForever() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(60, now: epoch)
    // The indication never arrives. After the timeout, the queue must unblock —
    // otherwise one dropped BLE packet silently kills HR forwarding for the session.
    controlPoint.forwardHeartRate(61, now: epoch + 11)
    #expect(recorder.writes.count == 2)
}

@Test func sendsBareOpCodeToDisableExternalHeartRate() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.disableExternalHeartRate(now: epoch)
    // No parameter byte: the spec's "empty request" form.
    #expect(recorder.writes == [Data([0x13])])
}

@Test func disablingIgnoresTheThrottleBecauseStaleHeartRateIsHarmful() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(60, now: epoch)
    controlPoint.didReceiveIndication(successIndication, now: epoch + 1)
    // The strap just dropped. Do not wait out the throttle — the sensor is currently
    // acting on a heart rate that no longer reflects reality.
    controlPoint.disableExternalHeartRate(now: epoch + 2)
    #expect(recorder.writes.count == 2)
    #expect(recorder.writes[1] == Data([0x13]))
}

@Test func disableWaitsForTheInFlightCommandRatherThanBeingRejected() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(60, now: epoch)
    // The strap drops before the sensor has acknowledged the heart rate write.
    // Spec §3.2.1.1: writing while a procedure is in progress is answered with
    // "Procedure Already In Progress" — the disable would be REJECTED, and since nothing
    // retries it, the sensor would go on estimating temperature from a frozen heart rate.
    // It must be queued, not fired into the rejection.
    controlPoint.disableExternalHeartRate(now: epoch + 1)
    #expect(recorder.writes.count == 1)

    // Once the sensor answers the heart rate write, the queued disable goes out.
    controlPoint.didReceiveIndication(successIndication, now: epoch + 2)
    #expect(recorder.writes.count == 2)
    #expect(recorder.writes[1] == Data([0x13]))
}

@Test func aQueuedDisableOutranksAFurtherHeartRateUpdate() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(60, now: epoch)
    controlPoint.disableExternalHeartRate(now: epoch + 1)
    // A stray late notification must not re-arm the heart rate we are trying to clear.
    controlPoint.forwardHeartRate(61, now: epoch + 12)
    #expect(recorder.writes.last == Data([0x13]))
    #expect(!recorder.writes.contains(Data([0x13, 0x3D])))   // 61 = 0x3D
}

@Test func reportsTheSensorsResultCode() {
    let (controlPoint, _) = makeControlPoint()
    var results: [CoreTempControlPoint.ResultCode?] = []
    controlPoint.onResult = { results.append($0) }

    controlPoint.forwardHeartRate(60, now: epoch)
    controlPoint.didReceiveIndication(successIndication, now: epoch + 1)
    #expect(results == [.success])
}

@Test func surfacesAnUnsupportedOpCodeRatherThanAssumingSuccess() {
    let (controlPoint, _) = makeControlPoint()
    var results: [CoreTempControlPoint.ResultCode?] = []
    controlPoint.onResult = { results.append($0) }

    controlPoint.forwardHeartRate(60, now: epoch)
    // OpCode 0x13 only exists in CORE spec V2.2 (2024-07-04). Older sensor firmware
    // answers "Op Code not supported" — and if that is read as success, the app relays
    // forever into a void while claiming the accuracy benefit it is not getting.
    controlPoint.didReceiveIndication(Data([0x80, 0x13, 0x02]), now: epoch + 1)
    #expect(results == [.opCodeNotSupported])
}

@Test func clampsOutOfRangeHeartRateIntoASingleByte() {
    let (controlPoint, recorder) = makeControlPoint()
    controlPoint.forwardHeartRate(300, now: epoch)
    #expect(recorder.writes == [Data([0x13, 0xFF])])
}
