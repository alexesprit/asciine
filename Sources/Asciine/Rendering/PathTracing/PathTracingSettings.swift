import Foundation

struct PathTracingSettings: Equatable {
    /// Encoded in PathTrace.metal's mode function constant. The first three
    /// passes are diagnostics. Transport evaluates the full path estimator.
    enum Pass: UInt32 {
        case visibility = 1
        case shadows = 2
        case mirror = 3
        case transport = 4
    }

    enum Denoise: String {
        case off, spatial, stable, adaptive
    }

    enum Temporal: String {
        case off, bounded
    }

    enum AreaSampling: String {
        case area, power, stratified
    }

    var areaSampling: AreaSampling = .stratified
    var multipleImportance = true
    var suppressIsolated = true
    var pass: Pass = .transport
    var denoise: Denoise = .adaptive
    var sampling = RaytraceSampling(samples: 4)
    var accumulate = false
    var diagnostics = false
    var temporal: Temporal = .off
    var freshOnly = false

    var effectiveFireflyFilter: Bool { denoise != .off && suppressIsolated }

    static let saverPreset = Self(temporal: .bounded)
    static let diagnosticSamples: [UInt32] = [1, 2, 4, 8, 16]

    var temporalCompatibilityIssue: String? {
        guard temporal == .bounded,
            pass != .transport || accumulate || ![1, 2, 4].contains(sampling.samples)
        else { return nil }
        return "Bounded temporal accumulation requires fixed 1, 2, or 4 spp without progressive accumulation."
    }

    struct Resolution {
        let requested: PathTracingSettings
        let effective: PathTracingSettings
        let reason: String?

        var summary: String {
            let samples = "\(effective.sampling.samples) spp"
            guard let reason else { return "\(samples) · Temporal \(effective.temporal.rawValue)" }
            return "\(samples) · Temporal \(requested.temporal.rawValue) → \(effective.temporal.rawValue)\n\(reason)"
        }
    }

    /// Diagnostic hosts retain requested spp; unsupported history resolves visibly to off.
    /// Strict callers (CLI and PathTracer) use the same compatibility issue as an error.
    func resolvingTemporal() -> Resolution {
        let reason = temporalCompatibilityIssue
        var effective = self
        if reason != nil {
            effective.temporal = .off
            effective.freshOnly = false
        }
        return Resolution(requested: self, effective: effective, reason: reason)
    }
}

struct PathTracingError: LocalizedError {
    var errorDescription: String?

    init(_ message: String) { errorDescription = message }
}
