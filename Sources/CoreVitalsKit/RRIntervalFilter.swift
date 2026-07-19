import Foundation

/// Rejects non-sinus beats from the RR stream before they reach the HRV maths.
///
/// Three gates, in order:
/// 1. An absolute physiological range (30-200 bpm by default).
/// 2. A deviation gate against the median of recently *accepted* intervals. Using a
///    median of accepted beats — rather than the immediately preceding beat — means a
///    single artifact cannot drag the reference with it and reject the good beats after it.
/// 3. A regime-change escape, which exists to prevent gate 2 from deadlocking.
///
/// Gate 3 is not optional cleverness; without it the filter has a fatal failure mode.
/// The reference median only advances on an *accept*. If the heart rate moves faster than
/// the deviation band — a sprint start, an interval, a hard climb — every genuine beat
/// lands outside the band, every beat is rejected, and because rejections never update the
/// reference, the median stays pinned at the old resting value and *nothing is ever
/// accepted again* until the heart rate comes back down. The user's HRV silently goes
/// blank for exactly the minutes they were training hardest.
///
/// The escape: a run of consecutive rejections that *agree with each other* means the heart
/// moved. A run that disagrees with itself is just noise. Requiring self-coherence is what
/// separates the two — a plain run-length counter would happily adopt three wild artifacts
/// as the new normal.
public struct RRIntervalFilter: Sendable {
    public enum Outcome: Equatable, Sendable {
        case accepted
        case rejectedOutOfRange
        case rejectedDeviation
    }

    public struct Configuration: Sendable {
        /// 300 ms = 200 bpm, 2000 ms = 30 bpm.
        public var physiologicalRange: ClosedRange<Double>
        /// Maximum fractional distance from the reference median before a beat is rejected.
        public var maximumDeviationFraction: Double
        /// How many accepted intervals form the reference median.
        public var referenceWindowSize: Int
        /// How many consecutive, mutually-consistent rejections it takes to conclude the
        /// heart rate genuinely moved rather than the sensor glitching. Lower = adapts to
        /// hard efforts faster but is more easily fooled by artifact bursts.
        public var regimeChangeRunLength: Int

        public init(
            physiologicalRange: ClosedRange<Double> = 300...2000,
            maximumDeviationFraction: Double = 0.20,
            referenceWindowSize: Int = 5,
            regimeChangeRunLength: Int = 3
        ) {
            self.physiologicalRange = physiologicalRange
            self.maximumDeviationFraction = maximumDeviationFraction
            self.referenceWindowSize = referenceWindowSize
            self.regimeChangeRunLength = regimeChangeRunLength
        }
    }

    private let configuration: Configuration
    private var recentAccepted: [Double] = []
    /// The most recent in-range-but-rejected intervals. If these come to agree with each
    /// other, they are the new normal rather than a burst of noise.
    private var candidateRegime: [Double] = []

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public mutating func accept(_ milliseconds: Double) -> Outcome {
        // Physiologically impossible intervals are never evidence of anything. They do not
        // count toward a regime change, however many of them arrive.
        guard configuration.physiologicalRange.contains(milliseconds) else {
            return .rejectedOutOfRange
        }

        if let reference = median(of: recentAccepted) {
            let deviation = abs(milliseconds - reference) / reference
            if deviation > configuration.maximumDeviationFraction {
                candidateRegime.append(milliseconds)
                if candidateRegime.count > configuration.regimeChangeRunLength {
                    candidateRegime.removeFirst()
                }

                guard
                    candidateRegime.count >= configuration.regimeChangeRunLength,
                    isSelfConsistent(candidateRegime)
                else {
                    return .rejectedDeviation
                }

                // The heart moved. Adopt the run as the new reference and accept this beat
                // as part of it. The two or three beats that opened the run are lost — a
                // cheap price for not losing the entire effort.
                recentAccepted = candidateRegime
                candidateRegime = []
                return .accepted
            }
        }

        candidateRegime = []
        recentAccepted.append(milliseconds)
        if recentAccepted.count > configuration.referenceWindowSize {
            recentAccepted.removeFirst()
        }
        return .accepted
    }

    /// Call after a disconnection or a loss of skin contact — the beats from before the gap
    /// are no longer a valid reference for what the heart is doing now.
    public mutating func reset() {
        recentAccepted.removeAll()
        candidateRegime.removeAll()
    }

    /// True when every interval in the run sits inside the deviation band of the run's own
    /// median — i.e. the run describes one coherent heart rate, not scattered noise.
    private func isSelfConsistent(_ intervals: [Double]) -> Bool {
        guard let centre = median(of: intervals) else { return false }
        return intervals.allSatisfy {
            abs($0 - centre) / centre <= configuration.maximumDeviationFraction
        }
    }

    private func median(of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }
}
