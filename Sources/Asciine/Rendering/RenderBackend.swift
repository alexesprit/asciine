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

package enum SceneChoice: String, CaseIterable {
    case aquarium, spheres
    case oceanDrive = "ocean-drive"

    var supportedBackends: [RenderBackend] {
        switch self {
        case .aquarium, .spheres, .oceanDrive: return [.cpu, .gpu]
        }
    }
}
