import Foundation

/// Time-domain heart rate variability metrics over a set of RR intervals.
///
/// Feed these only *filtered* intervals (see `RRIntervalFilter`) — both metrics are
/// dominated by outliers, and one artifact is enough to make the output meaningless.
public enum HRVCalculator {
    /// Standard deviation of NN intervals, in milliseconds.
    /// This is the only HRV metric HealthKit can store (`heartRateVariabilitySDNN`).
    public static func sdnn(intervalsMilliseconds intervals: [Double]) -> Double? {
        guard intervals.count >= 2 else { return nil }
        let count = Double(intervals.count)
        let mean = intervals.reduce(0, +) / count
        let sumOfSquares = intervals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        return (sumOfSquares / (count - 1)).squareRoot()
    }

    /// Root mean square of successive differences, in milliseconds.
    /// HealthKit has no type for this, so it is displayed but not written.
    public static func rmssd(intervalsMilliseconds intervals: [Double]) -> Double? {
        guard intervals.count >= 2 else { return nil }
        let differences = zip(intervals.dropFirst(), intervals).map { $0 - $1 }
        let meanSquare = differences.reduce(0) { $0 + $1 * $1 } / Double(differences.count)
        return meanSquare.squareRoot()
    }
}
