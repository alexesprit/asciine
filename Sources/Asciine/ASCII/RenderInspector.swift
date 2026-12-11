import Metal

enum InspectionView: String, CaseIterable {
    case ascii, packedRGB, blurredGlow, surfaceCoverage, forwardDepth, shadingNormals
    case preSpatialRadiance, postSpatialRadiance

    var title: String {
        switch self {
        case .ascii: return "ASCII"
        case .packedRGB: return "Packed Cell RGB"
        case .blurredGlow: return "Blurred Glow"
        case .surfaceCoverage: return "Surface Coverage"
        case .forwardDepth: return "Forward Depth"
        case .shadingNormals: return "Shading Normals"
        case .preSpatialRadiance: return "Pre-spatial Surface Radiance"
        case .postSpatialRadiance: return "Post-spatial Surface Radiance"
        }
    }

    var showsExposure: Bool { self == .preSpatialRadiance || self == .postSpatialRadiance }
}

struct InspectionRequest: Equatable {
    var view: InspectionView = .ascii
    var exposureEV: Float = 0
    var depthLimit: Float = 100
}

/// Only completed-frame metadata crosses the development host bridge.
struct InspectionFrame {
    enum Sources {
        case cpu
        case raster(hasDepth: Bool)
        case trace(hasGuide: Bool, hasTransport: Bool, hasFilteredRadiance: Bool)

        func unavailableReason(for view: InspectionView) -> String? {
            switch (self, view) {
            case (_, .ascii), (_, .packedRGB), (_, .blurredGlow):
                return nil
            case (.cpu, _):
                return "This view requires a Metal rendering resource."
            case (.raster, .surfaceCoverage), (.trace, .surfaceCoverage):
                return nil
            case (.raster(let hasDepth), .forwardDepth):
                return hasDepth ? nil : "The raster frame has no depth mapping."
            case (.raster, _):
                return "This view requires path tracing."
            case (.trace(let hasGuide, _, _), .forwardDepth),
                (.trace(let hasGuide, _, _), .shadingNormals):
                return hasGuide ? nil : "The trace frame has no normal/depth guide."
            case (.trace(_, let hasTransport, _), .preSpatialRadiance):
                return hasTransport ? nil : "This trace pass does not evaluate surface transport."
            case (.trace(_, let hasTransport, let hasFiltered), .postSpatialRadiance):
                if !hasTransport { return "This trace pass does not evaluate surface transport." }
                return hasFiltered ? nil : "Spatial filtering produced no separate surface result."
            }
        }
    }

    let request: InspectionRequest
    let sources: Sources
    let linearLight: Bool
    let extendedRange: Bool
    var effective: InspectionView = .ascii
    var failure: String?
    var traceSampling: String?

    var explanation: String {
        switch effective {
        case .ascii:
            return "Ordinary ASCII composition."
        case .packedRGB, .blurredGlow:
            let signal =
                effective == .packedRGB
                ? "Stored cell RGB after resolve, including grid overlays and HUD. The glyph byte is ignored."
                : "Final blurred glow on the cell grid, before viewport interpolation and composition strength."
            let domain = linearLight ? "Linear RGB encoded to sRGB." : "Display-space RGB."
            let range = extendedRange ? " Extended-range values are clipped to SDR for display." : ""
            return "\(signal) \(domain)\(range)"
        case .surfaceCoverage:
            if case .trace = sources {
                return
                    "White marks tagged primary hits, including hits without valid surface transport. Black marks untagged cells. Sky and volume are outside this mask."
            }
            return
                "White marks a winning raster surface (full tag nonzero). Black marks uncovered cells. Glyph ink and fractional coverage are independent."
        case .forwardDepth:
            let signal =
                if case .trace = sources { "Tagged guide hits." } else { "Winning raster depths include detail bias." }
            return
                "Camera-forward depth in scene units. White at 0, black at \(request.depthLimit.formatted(.number.precision(.fractionLength(1)))) or farther. Purple marks invalid cells. \(signal)"
        case .shadingNormals:
            return "World-space shading normal XYZ maps to RGB as 0.5 × XYZ + 0.5. Purple marks invalid cells."
        case .preSpatialRadiance, .postSpatialRadiance:
            let stage = effective == .preSpatialRadiance ? "Before spatial filtering." : "After spatial filtering."
            let sampling = traceSampling.map { " \($0)." } ?? ""
            return
                "\(stage) Scene-linear surface radiance. Background sky and volumetric in-scatter are separate contributions.\(sampling) Inspector EV scales radiance before a fixed highlight shoulder and sRGB encoding."
        }
    }
}

/// Only used during final encoding. The command buffer retains these bindings
/// for execution. Producers own the textures and keep their existing lifetime.
enum InspectionInput {
    case packed(MTLTexture)
    case coverage(MTLTexture)
    case rasterDepth(MTLTexture, tags: MTLTexture, mapping: MetalRasterDepth)
    case traceGuide(MTLTexture, tags: MTLTexture, normals: Bool)
    case radiance(MTLTexture)

    var fragment: String {
        switch self {
        case .packed: return "inspect_packed"
        case .coverage: return "inspect_coverage"
        case .rasterDepth: return "inspect_raster_depth"
        case .traceGuide: return "inspect_trace_guide"
        case .radiance: return "inspect_radiance"
        }
    }

    var source: MTLTexture {
        switch self {
        case .packed(let texture), .coverage(let texture), .rasterDepth(let texture, _, _),
            .traceGuide(let texture, _, _), .radiance(let texture):
            return texture
        }
    }
}
