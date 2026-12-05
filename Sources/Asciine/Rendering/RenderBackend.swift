enum RenderBackend: String, CaseIterable {
    case cpu, gpu

    init?(rawValue: String) {
        switch rawValue {
        case "cpu": self = .cpu
        case "gpu", "hybrid": self = .gpu
        default: return nil
        }
    }

    var title: String { self == .cpu ? "CPU" : "GPU" }
    var telemetryID: Int { self == .cpu ? 0 : 1 }
}

enum SceneChoice: String, CaseIterable {
    case aquarium, spheres
    case oceanDrive = "ocean-drive"

    var supportedBackends: [RenderBackend] {
        switch self {
        case .aquarium, .spheres, .oceanDrive: return [.cpu, .gpu]
        }
    }
}
