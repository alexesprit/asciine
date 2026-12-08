package enum RenderBackend: String, CaseIterable {
    case cpu, gpu

    package init?(rawValue: String) {
        switch rawValue {
        case "cpu": self = .cpu
        case "gpu", "hybrid": self = .gpu
        default: return nil
        }
    }

    package var title: String { self == .cpu ? "CPU" : "GPU" }
    package var telemetryID: Int { self == .cpu ? 0 : 1 }
}

package enum RenderTechnique: String, CaseIterable {
    case rasterization
    case pathTracing = "path-tracing"

    package var title: String {
        switch self {
        case .rasterization: return "Rasterization"
        case .pathTracing: return "Path tracing"
        }
    }
}

package enum SceneChoice: String, CaseIterable {
    case aquarium, spheres
    case oceanDrive = "ocean-drive"

    package var supportsPathTracing: Bool {
        switch self {
        case .aquarium: return false
        case .spheres, .oceanDrive: return true
        }
    }

    var supportedBackends: [RenderBackend] {
        switch self {
        case .aquarium, .spheres, .oceanDrive: return [.cpu, .gpu]
        }
    }
}
