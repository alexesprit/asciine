import AsciineRenderToolSupport
import Foundation
import Metal
import simd

@testable import AsciineEngine

func runAquariumColorAudit(_ output: String) throws {
    let folder = try newSnapshotDirectory(output)
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
        let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm)
    else { throw offscreenFailure("Aquarium color audit requires Metal.") }
    let metrics = GridMetrics(pixels: CGSize(width: 864, height: 528), cellWidth: 4)
    renderer.layout(metrics)
    renderer.hud.showStatus = false
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: 864, height: 528, mipmapped: false)
    descriptor.usage = .renderTarget
    guard let target = device.makeTexture(descriptor: descriptor) else { throw offscreenFailure("No audit target.") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    let variants: [(String, NSDictionary)] = [
        ("production", [:]), ("no-absorption", ["absorptionRed": 0, "absorptionGreen": 0, "absorptionBlue": 0]),
        ("red-half", ["absorptionRed": 0.5]), ("no-scattering", ["scattering": 0]),
        ("no-red-absorption", ["absorptionRed": 0]), ("no-green-absorption", ["absorptionGreen": 0]),
        ("no-blue-absorption", ["absorptionBlue": 0]),
        ("no-medium", [:]), ("exposure-half", ["exposure": 0.5]),
        ("exposure-double", ["exposure": 2]), ("no-glow", [:]), ("low-sky", [:]),
        ("warm-history", [:]),
        ("direct-only", ["fill": 0]), ("environment-only", ["fill": 0]), ("no-filter", [:]),
    ]
    var manifest: [[String: Any]] = []
    for time: Float in [0, 7.25, 20, 40] {
        for (variant, fields) in variants {
            let matched = variant == "production" || variant == "no-medium"
            let intensities: [Float?] = matched ? [nil] : (variant == "environment-only" ? [1] : [1, 2])
            for intensity in intensities {
                let diagnostics: ReefRenderParameters
                if let intensity {
                    diagnostics = ReefDiagnosticPayload.decode([
                        "directional": variant == "environment-only" ? 0 : intensity,
                        "glow": variant == "no-glow" ? 0 : 1,
                        "sky": variant == "direct-only" ? 0 : (variant == "low-sky" ? 0.25 : 1),
                    ])
                } else {
                    diagnostics = ReefDiagnosticPayload.decode(variant == "no-medium" ? ["waterOptics": false] : nil)
                }
                let offsets: [Float] = variant == "production" ? [-1.5, 0, 2.5] : [0]
                for offset in offsets {
                    for glyphStyle in [GlyphStyle.classic, .lines] {
                        let name = "\(time)-\(variant)-\(diagnostics.directional)-z\(offset)-\(glyphStyle.rawValue)"
                        let reef = ReefScene(
                            cols: metrics.cols, rows: metrics.rows, cellAspect: 2, seed: 7, clock: .fixed(43_200))
                        reef.advance(time)
                        reef.configureDiagnostics(diagnostics)
                        let input = try reef.makeTraceInput(
                            device: device, pass: .transport,
                            options: matched ? ReefTraceOptions() : ReefTraceInspection.decode(fields))
                        let tracer = try renderer.makePathTracer(
                            input: input,
                            settings: PathTracingSettings(
                                denoise: variant == "no-filter" ? .off : .adaptive,
                                diagnostics: true, temporal: .bounded))
                        _ = renderer.selectGlyphStyle(glyphStyle)
                        var camera = reef.cam
                        camera.pos.z += offset
                        for _ in 0..<(variant == "warm-history" ? 8 : 1) {
                            try waitForRaytrace(
                                renderer.drawTrace(tracer, camera: camera, style: reef.style, pass: pass, present: nil))
                        }
                        let layers = try readTraceDiagnostics(tracer, device: device)
                        let directory = folder.appendingPathComponent(name)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                        for (index, plane) in [
                            "normal-depth.f32", "tags.u32", "cells.rgba8", "attributes.f32", "effects.f32",
                            "material-slots.u32", "raw-attributes.f32", "fresh-radiance.f32", "temporal-radiance.f32",
                            "temporal-stats.f32", "temporal-events.u32",
                        ].enumerated() {
                            try Data(layers[index]).write(to: directory.appendingPathComponent(plane))
                        }
                        if tracer.hasVolumeRadiance {
                            try Data(layers.last!).write(to: directory.appendingPathComponent("volume-radiance.f32"))
                        }
                        guard let pixels = try readOffscreen([target], queue: queue).first else {
                            throw offscreenFailure("No aquarium color readback.")
                        }
                        try Data(pixels).write(to: directory.appendingPathComponent("final.bgra8"))
                        try writeOffscreenPNG(
                            pixels, width: 864, height: 528, to: folder.appendingPathComponent(name + ".png"))
                        let absorption = input.medium?.absorption ?? .zero
                        manifest.append([
                            "name": name, "time": time, "variant": variant, "key_multiplier": diagnostics.directional,
                            "camera_z": camera.pos.z, "style": glyphStyle.rawValue,
                            "camera": [camera.pos.x, camera.pos.y, camera.pos.z, camera.focal, camera.cx, camera.cy],
                            "fish_position": [reef.world.fish.pos.x, reef.world.fish.pos.y, reef.world.fish.pos.z],
                            "direction": [
                                input.lighting().direction.x, input.lighting().direction.y,
                                input.lighting().direction.z,
                            ],
                            "key_rgb": [
                                input.lighting().directional.x, input.lighting().directional.y,
                                input.lighting().directional.z,
                            ],
                            "absorption": [absorption.x, absorption.y, absorption.z],
                            "water_optics": input.medium != nil, "scattering": input.medium?.scattering ?? 0,
                            "seed": 7, "spp": 4, "bounces": 2,
                            "history_frames": variant == "warm-history" ? 8 : 1,
                            "cols": metrics.cols, "rows": metrics.rows, "exposure": input.resolveExposure,
                            "output_transform": TraceOutputTransform.boundedPeak.rawValue,
                            "pigments": input.materials.map { [$0.pigment.x, $0.pigment.y, $0.pigment.z] },
                        ])
                    }
                }
            }
        }
        print("aquarium-color-audit: \(time)s")
    }
    try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appendingPathComponent("manifest.json"))
    print("Aquarium color audit: \(manifest.count) captures in \(folder.path)")
}
