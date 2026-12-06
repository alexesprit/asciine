import Foundation

struct PathTracingSettings {
    enum Pass: UInt32 {
        case visibility = 1
        case shadows
        case mirror
        case transport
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
    var reflectionHistory = false
    var temporal: Temporal = .off
    var freshOnly = false
}

struct PathTracingError: LocalizedError {
    var errorDescription: String?

    init(_ message: String) { errorDescription = message }
}
