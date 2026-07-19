import Foundation
import HealthKit
import os

/// Persists the raw beat-to-beat interval series to HealthKit.
///
/// HealthKit can only store SDNN, but RMSSD (and every frequency-domain metric) is
/// recoverable from the raw intervals. Storing the series means today's choice of SDNN
/// does not permanently discard the ability to compute anything else.
///
/// An actor because `HKHeartbeatSeriesBuilder` is not safe to drive from several tasks
/// at once, and beats arrive from the BLE queue while rotation runs on a timer.
actor HeartbeatSeriesRecorder {
    /// Cap on a single series, so one series does not accumulate for days.
    private static let seriesDuration: TimeInterval = 3600

    private let store: HKHealthStore
    private let logger = Logger(subsystem: AppIdentity.subsystem, category: "HeartbeatSeries")

    private var builder: HKHeartbeatSeriesBuilder?
    private var seriesStart: Date?
    private var elapsed: TimeInterval = 0
    private var beatCount = 0
    /// Set when a beat was dropped, so the next *real* beat is flagged gap-preceded.
    private var pendingGap = false

    init(store: HKHealthStore) {
        self.store = store
    }

    /// Records one accepted beat. `intervalMilliseconds` is the interval that *preceded* it.
    /// Pass only beats the artifact filter accepted — see `markGap` for the rest.
    func record(intervalMilliseconds: Double, now: Date) async {
        await rotateIfNeeded(now: now)

        if builder == nil {
            builder = HKHeartbeatSeriesBuilder(
                healthStore: store,
                device: HealthKitSink.polarDevice,
                start: now
            )
            seriesStart = now
            elapsed = 0
            beatCount = 0
            // The first beat of a series has nothing before it.
            pendingGap = false
        }

        guard let builder else { return }

        elapsed += intervalMilliseconds / 1000.0
        do {
            try await builder.addHeartbeat(at: elapsed, precededByGap: pendingGap)
            beatCount += 1
            pendingGap = false
        } catch {
            // A failed beat must not take the pipeline down — SDNN samples are written
            // independently and remain correct.
            logger.error("Failed to add heartbeat: \(error.localizedDescription)")
        }
    }

    /// Records that a beat was dropped by the artifact filter.
    ///
    /// The timeline still advances — the interval is real elapsed time even though the beat
    /// that produced it is not trustworthy — but nothing is written, and the next accepted
    /// beat is flagged `precededByGap`. Writing the rejected interval as a heartbeat instead
    /// would inject the exact artifacts the filter removes into the series that exists so
    /// HRV can be recomputed *cleanly* later, which defeats the point of keeping it.
    func markGap(advancingByMilliseconds milliseconds: Double) {
        elapsed += milliseconds / 1000.0
        pendingGap = true
    }

    /// Closes the current series. Call on disconnect and on app suspension — an
    /// unfinished series is never visible in Health.
    func finish(now: Date) async {
        guard let builder else { return }
        self.builder = nil
        seriesStart = nil
        elapsed = 0
        beatCount = 0
        pendingGap = false
        do {
            _ = try await builder.finishSeries()
        } catch {
            logger.error("Failed to finish heartbeat series: \(error.localizedDescription)")
        }
    }

    private func rotateIfNeeded(now: Date) async {
        guard seriesStart != nil else { return }

        // `HKHeartbeatSeriesBuilder.maximumCount` is 1000, and the SDK is explicit that
        // "any calls to addHeartbeat... once maximumCount has been reached will fail".
        // At ~1 beat/second that ceiling arrives in roughly 15 minutes — so rotating on
        // the hour alone would leave ~45 minutes of every hour silently erroring out and
        // being dropped. Rotate on whichever limit comes first.
        let reachedCapacity = beatCount >= HKHeartbeatSeriesBuilder.maximumCount
        let reachedDuration = seriesStart.map {
            now.timeIntervalSince($0) >= Self.seriesDuration
        } ?? false

        guard reachedCapacity || reachedDuration else { return }

        await finish(now: now)
        // The next beat opens a fresh series, across a boundary later analysis cannot see through.
        pendingGap = true
    }
}
