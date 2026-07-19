import Foundation
import HealthKit
import os
import SwiftUI
import CoreVitalsKit

@MainActor
@Observable
final class VitalsCoordinator {
    /// Beat-series work, serialized. Beats MUST reach the recorder in order — it
    /// accumulates elapsed time and attaches gap flags positionally — and independent
    /// unstructured `Task`s contending for the same actor have no ordering guarantee.
    /// One stream consumed by one task is the guarantee.
    private enum BeatEvent: Sendable {
        case beat(intervalMilliseconds: Double, at: Date)
        case gap(advancingByMilliseconds: Double)
        case finish(at: Date)
    }

    private let hub = SensorHub()
    let accessories = AccessoryStore()
    private let sink: HealthSink
    private let series: HeartbeatSeriesRecorder
    private let logger = Logger(subsystem: AppIdentity.subsystem, category: "Coordinator")

    private let beatStream: AsyncStream<BeatEvent>
    private let beats: AsyncStream<BeatEvent>.Continuation

    private var filter = RRIntervalFilter()
    private var aggregator = SampleAggregator()
    /// Samples HealthKit refused, retried on the next window rather than dropped.
    private var pending: [VitalSample] = []
    /// Recent RR intervals, kept only to show a live RMSSD that HealthKit cannot store.
    private var recentIntervals: [Double] = []
    private var hadContact = true

    private(set) var heartRate: Int?
    private(set) var sdnn: Double?
    private(set) var rmssd: Double?
    private(set) var temperature: Double?
    private(set) var quality: CoreDataQuality?
    private(set) var connections = SensorHub.Connections()
    private(set) var samplesWritten = 0
    private(set) var lastWriteError: String?
    /// Set when the CORE sensor rejects the heart-rate relay — e.g. firmware older than
    /// CORE spec V2.2, which does not know OpCode 0x13.
    private(set) var relayRejected: CoreTempControlPoint.ResultCode?

    init(store: HKHealthStore = HKHealthStore()) {
        self.sink = HealthKitSink(store: store)
        self.series = HeartbeatSeriesRecorder(store: store)
        (beatStream, beats) = AsyncStream.makeStream(of: BeatEvent.self)
    }

    /// Everything that must happen synchronously at process launch.
    ///
    /// Bluetooth is deliberately NOT gated behind HealthKit authorization. Awaiting the
    /// Health sheet first would mean (a) on a background relaunch, where no UI is ever
    /// shown, the central manager is never created and state restoration never fires, and
    /// (b) any transient authorization failure permanently disables all data collection
    /// for the session. Collection and persistence are independent concerns; a broken
    /// Health write must never stop the sensors.
    func startBluetooth() {
        Task { [series, beatStream] in
            for await event in beatStream {
                switch event {
                case .beat(let milliseconds, let date):
                    await series.record(intervalMilliseconds: milliseconds, now: date)
                case .gap(let milliseconds):
                    await series.markGap(advancingByMilliseconds: milliseconds)
                case .finish(let date):
                    await series.finish(now: date)
                }
            }
        }

        // `SensorHub` creates its `CBCentralManager` with `queue: .main`, so every one of
        // these callbacks is already running on the main actor — the compiler just cannot
        // see that through a non-isolated closure. `assumeIsolated` states the fact
        // synchronously. Hopping with `Task { @MainActor in ... }` instead would compile,
        // but it would also let notifications be reordered, which corrupts both the RR
        // filter's reference median and the aggregator's windowing.
        hub.onConnectionChange = { [weak self] connections in
            MainActor.assumeIsolated { self?.connections = connections }
        }
        hub.onHeartRate = { [weak self] measurement, date in
            MainActor.assumeIsolated { self?.handle(measurement, at: date) }
        }
        hub.onTemperature = { [weak self] measurement, date in
            MainActor.assumeIsolated { self?.handle(measurement, at: date) }
        }
        hub.onHeartRateDisconnected = { [weak self] date in
            MainActor.assumeIsolated { self?.handleHeartRateDisconnected(at: date) }
        }
        hub.onControlPointResult = { [weak self] result in
            MainActor.assumeIsolated {
                self?.relayRejected = (result == .success) ? nil : result
            }
        }

        // Connect whenever the paired set actually changes — the `.activated` event at
        // launch (delivering previously paired sensors) and `.accessoryAdded` after the
        // picker both land here. Connecting only on picker dismissal is a race: the
        // added event arrives after `showPicker` returns, so the identifier list is
        // still empty at that moment and the new sensor never connects this session.
        accessories.onAccessoriesChanged = { [weak self] identifiers in
            self?.hub.connect(identifiers: identifiers)
        }

        accessories.activate()
        hub.start(identifiers: accessories.bluetoothIdentifiers)
    }

    /// Asks for Health permission. Safe to call from the UI, safe to fail, safe to retry.
    func requestHealthAuthorization() async {
        do {
            try await sink.requestAuthorization()
            lastWriteError = nil
        } catch {
            lastWriteError = error.localizedDescription
            logger.error("HealthKit authorization failed: \(error.localizedDescription)")
        }
    }

    /// Call after the accessory picker is dismissed, so newly paired sensors connect.
    func connectPairedSensors() {
        hub.connect(identifiers: accessories.bluetoothIdentifiers)
    }

    /// Set when `showPicker` itself fails — a swallowed picker error is
    /// indistinguishable from "no matching accessory nearby", which makes field
    /// debugging guesswork.
    private(set) var pickerError: String?

    func presentPicker() async {
        do {
            try await accessories.presentPicker()
            pickerError = nil
        } catch {
            pickerError = error.localizedDescription
            logger.error("Accessory picker failed: \(error.localizedDescription)")
        }
        connectPairedSensors()
    }

    private func handle(_ measurement: HeartRateMeasurement, at date: Date) {
        // A strap that has slipped still reports a number. It is not a heart rate.
        let hasContact = measurement.sensorContact != .noContact
        defer { hadContact = hasContact }

        guard hasContact else {
            // Beats resuming after a contact gap are not continuous with the beats before
            // it, and the pre-gap reference median may describe a heart rate that has since
            // moved. Reset here, exactly as on a full disconnect — otherwise the first
            // beats back are gated against a stale reference and wrongly rejected.
            if hadContact {
                filter.reset()
                recentIntervals.removeAll()
                beats.yield(.gap(advancingByMilliseconds: 0))
            }
            heartRate = nil
            return
        }

        heartRate = measurement.beatsPerMinute

        var accepted: [Double] = []
        for interval in measurement.rrIntervalsMilliseconds {
            switch filter.accept(interval) {
            case .accepted:
                accepted.append(interval)
                beats.yield(.beat(intervalMilliseconds: interval, at: date))
            case .rejectedOutOfRange, .rejectedDeviation:
                // Advance the series clock — the time really did elapse — but do not store
                // the artifact as a beat. The next good beat is flagged gap-preceded.
                beats.yield(.gap(advancingByMilliseconds: interval))
            }
        }

        recentIntervals.append(contentsOf: accepted)
        if recentIntervals.count > 120 { recentIntervals.removeFirst(recentIntervals.count - 120) }
        rmssd = HRVCalculator.rmssd(intervalsMilliseconds: recentIntervals)

        write(aggregator.ingest(
            beatsPerMinute: Double(measurement.beatsPerMinute),
            acceptedRRIntervalsMilliseconds: accepted,
            at: date
        ))
    }

    private func handle(_ measurement: CoreTemperatureMeasurement, at date: Date) {
        temperature = measurement.coreTemperatureCelsius
        quality = measurement.dataQuality
        write(aggregator.ingest(temperature: measurement, at: date))
    }

    private func handleHeartRateDisconnected(at date: Date) {
        heartRate = nil
        filter.reset()
        recentIntervals.removeAll()
        write(aggregator.flush(asOf: date))
        beats.yield(.finish(at: date))
    }

    private func write(_ samples: [VitalSample]) {
        guard !samples.isEmpty || !pending.isEmpty else { return }

        for sample in samples {
            if case .heartRateVariabilitySDNN(let milliseconds) = sample.kind {
                sdnn = milliseconds
            }
        }

        let batch = pending + samples
        pending = []

        Task { [sink] in
            do {
                try await sink.save(batch)
                self.samplesWritten += batch.count
                self.lastWriteError = nil
            } catch {
                // Re-queue for the next window rather than dropping. APPEND — do not
                // assign: two windows' saves can be in flight at once, and assigning would
                // let the second failure overwrite the first batch and silently lose it.
                self.pending = batch + self.pending
                self.lastWriteError = error.localizedDescription
                self.logger.error("HealthKit save failed: \(error.localizedDescription)")
            }
        }
    }
}
