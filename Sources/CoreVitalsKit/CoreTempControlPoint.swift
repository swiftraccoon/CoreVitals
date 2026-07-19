import Foundation

/// Relays the Polar H10's heart rate into the CORE sensor's CoreTemp Control Point.
///
/// Per CORE spec V2.2 §3.2.1.10, feeding the sensor a heart rate improves the accuracy
/// of its core-temperature estimate. The sensor can pair with a heart rate monitor
/// directly, but that would consume one of the H10's two BLE connections — this app
/// already holds one, so it relays instead.
///
/// Holds no CoreBluetooth types: the app injects `write`, which performs the GATT write.
///
/// Not `Sendable` by design — it is driven only from the CoreBluetooth delegate queue.
public final class CoreTempControlPoint {
    public static let opCodeExternalHeartRate: UInt8 = 0x13
    /// The sensor prefixes every indication with this (spec V2.2 Table 16).
    public static let responseOpCode: UInt8 = 0x80

    /// Spec V2.2 Table 17.
    public enum ResultCode: UInt8, Sendable {
        case success = 0x01
        case opCodeNotSupported = 0x02
        case invalidParameter = 0x03
        case operationFailed = 0x04
    }

    /// The sensor degrades its quality output if the heart rate it holds is unchanged
    /// for more than 15 s (spec V2.2 §3.2.1.10), so refresh comfortably inside that.
    private static let refreshInterval: TimeInterval = 5
    /// If an indication never arrives, unblock anyway — one dropped packet must not
    /// silently disable heart rate forwarding for the rest of the session.
    private static let indicationTimeout: TimeInterval = 10

    public var write: ((Data) -> Void)?
    /// The sensor's answer to the last command. `nil` means the indication was unparseable.
    /// Worth surfacing: OpCode 0x13 only exists as of spec V2.2, so a sensor on older
    /// firmware answers `.opCodeNotSupported` — and an app that assumes success will relay
    /// heart rate into a void forever while believing it is improving accuracy.
    public var onResult: ((ResultCode?) -> Void)?

    private var lastWriteAt: Date?
    private var inFlightSince: Date?
    /// A disable that could not be sent because a command was still in flight.
    private var disableQueued = false

    public init() {}

    /// Sends the current heart rate, subject to the throttle and the in-flight guard.
    public func forwardHeartRate(_ beatsPerMinute: Int, now: Date) {
        // A queued disable outranks any heart rate update: we are trying to clear the
        // sensor's heart rate, not refresh it.
        if disableQueued {
            flushQueuedDisable(now: now)
            return
        }
        guard isIdle(now: now), !isThrottled(now: now) else { return }
        let clamped = UInt8(max(0, min(255, beatsPerMinute)))
        send(Data([Self.opCodeExternalHeartRate, clamped]), now: now)
    }

    /// Clears the external heart rate. Call the moment the H10 disconnects: an empty
    /// request tells the sensor to stop acting on a heart rate that is now stale
    /// (spec V2.2 §3.2.1.10, Table 15).
    public func disableExternalHeartRate(now: Date) {
        // Bypasses the throttle — a stale heart rate actively degrades the temperature
        // estimate, so clearing it outranks rate limiting. It does NOT bypass the
        // in-flight guard: spec §3.2.1.1 says a command written while a procedure is in
        // progress is answered with "Procedure Already In Progress", i.e. it would be
        // rejected outright. Nothing retries a rejected write, so firing it now would
        // leave the sensor holding the frozen heart rate this method exists to clear.
        guard isIdle(now: now) else {
            disableQueued = true
            return
        }
        disableQueued = false
        send(Data([Self.opCodeExternalHeartRate]), now: now)
    }

    /// Called when the sensor indicates the result of the previous command.
    public func didReceiveIndication(_ data: Data, now: Date) {
        inFlightSince = nil
        let result = Self.parseResult(data)
        flushQueuedDisable(now: now)
        onResult?(result)
    }

    /// Call on disconnect — nothing is in flight across a dropped link, and the sensor
    /// forgets the external heart rate anyway.
    public func reset() {
        inFlightSince = nil
        lastWriteAt = nil
        disableQueued = false
    }

    static func parseResult(_ data: Data) -> ResultCode? {
        let bytes = [UInt8](data)
        // [responseOpCode 0x80][request op code][result code][optional parameters...]
        guard bytes.count >= 3, bytes[0] == responseOpCode else { return nil }
        return ResultCode(rawValue: bytes[2])
    }

    private func flushQueuedDisable(now: Date) {
        guard disableQueued, isIdle(now: now) else { return }
        disableQueued = false
        send(Data([Self.opCodeExternalHeartRate]), now: now)
    }

    private func isIdle(now: Date) -> Bool {
        guard let since = inFlightSince else { return true }
        return now.timeIntervalSince(since) >= Self.indicationTimeout
    }

    private func isThrottled(now: Date) -> Bool {
        guard let last = lastWriteAt else { return false }
        return now.timeIntervalSince(last) < Self.refreshInterval
    }

    private func send(_ data: Data, now: Date) {
        lastWriteAt = now
        inFlightSince = now
        write?(data)
    }
}
