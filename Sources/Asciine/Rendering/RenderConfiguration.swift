import Metal

struct RenderConfiguration: Equatable {
    var technique: RenderTechnique = .rasterization
    var backend: RenderBackend

    func resolve(sceneSupportsPathTracing: Bool, device: MTLDevice?) -> RenderSelection {
        let unavailable: PathTracingUnavailable?
        if technique == .rasterization {
            unavailable = nil
        } else if backend != .gpu {
            unavailable = .backend
        } else if !sceneSupportsPathTracing {
            unavailable = .scene
        } else {
            unavailable = PathTracingUnavailable.check(device)
        }
        return RenderSelection(requested: self, fallbackReason: unavailable)
    }
}

struct RenderSelection: Equatable {
    let requested: RenderConfiguration
    let fallbackReason: PathTracingUnavailable?

    var effective: RenderConfiguration {
        fallbackReason == nil ? requested : RenderConfiguration(backend: requested.backend)
    }
}

enum PathTracingUnavailable: String, Error {
    case backend, scene, platform, device

    static func check(_ device: MTLDevice?) -> Self? {
        guard #available(macOS 14, *) else { return .platform }
        guard let device, device.supportsRaytracing, device.supportsFamily(.apple9) else { return .device }
        return nil
    }

    var message: String {
        switch self {
        case .backend: return "Path tracing requires the Metal GPU backend."
        case .scene: return "This scene does not support path tracing."
        case .platform: return "Path tracing requires macOS 14 or newer."
        case .device: return "Path tracing requires a Metal GPU with hardware ray tracing and Apple9 support."
        }
    }
}
