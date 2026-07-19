import Foundation

/// Collects sensor readings into fixed wall-clock windows and emits one summary
/// sample per metric when a window closes.
///
/// Expects the caller to have already (a) filtered RR intervals through
/// `RRIntervalFilter` and (b) discarded readings taken with no sensor contact.
public struct SampleAggregator: Sendable {
    public struct Configuration: Sendable {
        public var windowDuration: TimeInterval
        /// Below this many surviving beats, a window's SDNN is noise and is not written.
        public var minimumBeatsForHRV: Int
        /// Core temperature below this quality is not written to Health.
        public var minimumTemperatureQuality: CoreDataQuality

        public init(
            windowDuration: TimeInterval = 60,
            minimumBeatsForHRV: Int = 30,
            minimumTemperatureQuality: CoreDataQuality = .fair
        ) {
            self.windowDuration = windowDuration
            self.minimumBeatsForHRV = minimumBeatsForHRV
            self.minimumTemperatureQuality = minimumTemperatureQuality
        }
    }

    private struct Window {
        let start: Date
        var heartRates: [Double] = []
        var rrIntervals: [Double] = []
        var temperatures: [Double] = []
        var worstTemperatureQuality: CoreDataQuality?
    }

    private let configuration: Configuration
    private var window: Window?
    /// The last window that actually produced samples. Guards against emitting a second,
    /// overlapping set of samples for a minute that was already closed early by `flush`.
    private var lastEmittedStart: Date?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public mutating func ingest(
        beatsPerMinute: Double,
        acceptedRRIntervalsMilliseconds intervals: [Double],
        at date: Date
    ) -> [VitalSample] {
        let emitted = rollWindow(to: date)
        window?.heartRates.append(beatsPerMinute)
        window?.rrIntervals.append(contentsOf: intervals)
        return emitted
    }

    public mutating func ingest(
        temperature: CoreTemperatureMeasurement,
        at date: Date
    ) -> [VitalSample] {
        let emitted = rollWindow(to: date)

        guard
            let celsius = temperature.coreTemperatureCelsius,
            let quality = temperature.dataQuality,
            quality >= configuration.minimumTemperatureQuality,
            quality != .notAvailable
        else {
            return emitted
        }

        window?.temperatures.append(celsius)
        // Record the worst quality seen, so the written sample never overstates
        // its own trustworthiness.
        if let current = window?.worstTemperatureQuality {
            window?.worstTemperatureQuality = min(current, quality)
        } else {
            window?.worstTemperatureQuality = quality
        }
        return emitted
    }

    /// Closes any open window. Call when the sensors disconnect or the app is
    /// about to be suspended, so the final partial minute is not lost.
    public mutating func flush(asOf date: Date) -> [VitalSample] {
        guard let open = window else { return [] }
        window = nil
        return close(open)
    }

    /// Advances to the window containing `date`, emitting the previous window's
    /// samples if it just closed.
    private mutating func rollWindow(to date: Date) -> [VitalSample] {
        let start = windowStart(containing: date)

        guard let open = window else {
            // Never re-open a minute that has already been written. `flush` closes the
            // current minute early when a sensor disconnects; if the *other* sensor is
            // still streaming, its next reading falls in that same minute and would
            // otherwise open a fresh window with an identical start — producing a second
            // sample spanning exactly the same 60 seconds. Health would then hold two
            // overlapping values for that minute, and a strap dropping mid-minute is a
            // routine event, not an edge case.
            guard start != lastEmittedStart else { return [] }
            window = Window(start: start)
            return []
        }

        guard open.start != start else { return [] }

        window = Window(start: start)
        return close(open)
    }

    private mutating func close(_ window: Window) -> [VitalSample] {
        let emitted = samples(from: window)
        // Only a window that produced something blocks its minute; a window that was
        // entirely gated out (e.g. all readings below the quality floor) leaves the minute
        // open for data that may still arrive.
        if !emitted.isEmpty {
            lastEmittedStart = window.start
        }
        return emitted
    }

    private func windowStart(containing date: Date) -> Date {
        let duration = configuration.windowDuration
        let bucket = (date.timeIntervalSinceReferenceDate / duration).rounded(.down) * duration
        return Date(timeIntervalSinceReferenceDate: bucket)
    }

    private func samples(from window: Window) -> [VitalSample] {
        let start = window.start
        let end = start.addingTimeInterval(configuration.windowDuration)
        var samples: [VitalSample] = []

        if !window.heartRates.isEmpty {
            let mean = window.heartRates.reduce(0, +) / Double(window.heartRates.count)
            samples.append(VitalSample(kind: .heartRate(beatsPerMinute: mean), start: start, end: end))
        }

        if window.rrIntervals.count >= configuration.minimumBeatsForHRV,
           let sdnn = HRVCalculator.sdnn(intervalsMilliseconds: window.rrIntervals) {
            samples.append(
                VitalSample(kind: .heartRateVariabilitySDNN(milliseconds: sdnn), start: start, end: end)
            )
        }

        if !window.temperatures.isEmpty, let quality = window.worstTemperatureQuality {
            let mean = window.temperatures.reduce(0, +) / Double(window.temperatures.count)
            samples.append(
                VitalSample(kind: .bodyTemperature(celsius: mean, quality: quality), start: start, end: end)
            )
        }

        return samples
    }
}
