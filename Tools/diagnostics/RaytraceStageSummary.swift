import Foundation

/// Diagnostic stage intervals in caller-supplied units. Missing entries are unavailable, not zero.
package struct RaytraceStageSummary {
    private var samples: [String: (sum: Double, count: Int)] = [:]

    package init() {}

    package mutating func record(_ frame: [String: Double]) {
        for (stage, duration) in frame where duration.isFinite && duration >= 0 {
            samples[stage, default: (0, 0)].sum += duration
            samples[stage, default: (0, 0)].count += 1
        }
    }

    package func count(_ stage: String) -> Int { samples[stage]?.count ?? 0 }

    package func mean(_ stage: String) -> Double? {
        guard let sample = samples[stage] else { return nil }
        return sample.sum / Double(sample.count)
    }

}

/// One-based ceil(0.95 * N), accepting unsorted finite samples; empty input is unavailable.
public func nearestRankP95(_ samples: [Double]) -> Double? {
    guard !samples.isEmpty else { return nil }
    let sorted = samples.sorted()
    return sorted[sorted.count - sorted.count / 20 - 1]
}
