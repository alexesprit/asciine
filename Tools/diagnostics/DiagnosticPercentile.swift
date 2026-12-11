import Foundation

/// One-based ceil(0.95 * N) for ascending finite samples; empty input is unavailable.
public func nearestRankP95(sortedSamples: [Double]) -> Double? {
    guard !sortedSamples.isEmpty else { return nil }
    return sortedSamples[sortedSamples.count - sortedSamples.count / 20 - 1]
}
