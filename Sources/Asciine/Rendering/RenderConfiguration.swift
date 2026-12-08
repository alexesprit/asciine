import Metal

package struct RenderConfiguration: Equatable {
    package var technique: RenderTechnique = .rasterization
    package var backend: RenderBackend

    package init(technique: RenderTechnique = .rasterization, backend: RenderBackend) {
        self.technique = technique
        self.backend = backend
    }

    package func resolve(sceneSupportsPathTracing: Bool, device: MTLDevice?) -> RenderSelection {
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

package struct RenderSelection: Equatable {
    package let requested: RenderConfiguration
    package let fallbackReason: PathTracingUnavailable?

    package var effective: RenderConfiguration {
        fallbackReason == nil ? requested : RenderConfiguration(backend: requested.backend)
    }
}

package enum PathTracingUnavailable: String, Error {
    case backend, scene, platform, device

    package static func check(_ device: MTLDevice?) -> Self? {
        guard #available(macOS 14, *) else { return .platform }
        guard let device, device.supportsRaytracing, device.supportsFamily(.apple9) else { return .device }
        return nil
    }

    package var message: String {
        switch self {
        case .backend: return "Path tracing requires the Metal GPU backend."
        case .scene: return "This scene does not support path tracing."
        case .platform: return "Path tracing requires macOS 14 or newer."
        case .device: return "Path tracing requires a Metal GPU with hardware ray tracing and Apple9 support."
        }
    }
}
