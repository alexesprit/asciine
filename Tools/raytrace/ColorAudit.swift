import AsciineRenderToolSupport
import Foundation
import Metal
import simd

@testable import AsciineEngine

/// Two neutral-lit diffuse cards exercise the same tracer, resolve, atlas and compositor as the saver.
func runColorAudit(_ arguments: [String]) throws {
    if arguments.first == "aquarium" {
        guard arguments.count == 2 else {
            throw offscreenFailure("Usage: asciine-render raytrace color-audit aquarium NEW_DIRECTORY")
        }
        try runAquariumColorAudit(arguments[1])
        return
    }
    var args = arguments
    var outputTransform = TraceOutputTransform.legacy
    if let index = args.firstIndex(of: "--output-transform") {
        guard index + 1 < args.count, let mode = TraceOutputTransform(rawValue: args[index + 1]) else {
            throw offscreenFailure("Expected --output-transform legacy|bounded-peak.")
        }
        outputTransform = mode
        args.removeSubrange(index...(index + 1))
    }
    guard args.count == 1, args[0] != "aquarium" else {
        throw offscreenFailure("Usage: asciine-render raytrace color-audit [aquarium] NEW_DIRECTORY")
    }
    let folder = try newSnapshotDirectory(args[0])
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
        let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm)
    else { throw offscreenFailure("Color audit requires Metal.") }
    let size = CGSize(width: 384, height: 192)
    let metrics = GridMetrics(pixels: size, cellWidth: 8)
    renderer.layout(metrics)
    renderer.hud.showStatus = false
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: 384, height: 192, mipmapped: false)
    descriptor.usage = .renderTarget
    let target = try requireAuditTexture(device.makeTexture(descriptor: descriptor))
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    let pigments = [V3(1, 0.25, 0.02), V3(repeating: 0.9)]
    var mesh = ReefTraceMesh()
    for (index, bounds) in [(-1.5 as Float, -0.05 as Float), (0.05, 1.5)].enumerated() {
        let start = UInt32(mesh.vertices.count)
        for p in [V3(bounds.0, -0.8, 0), V3(bounds.1, -0.8, 0), V3(bounds.1, 0.8, 0), V3(bounds.0, 0.8, 0)] {
            _ = mesh.add(p, V3(0, 0, 1))
        }
        mesh.triangle(start, start + 1, start + 2, UInt32(index), tag: UInt32(index + 1) << 8 | 2)
        mesh.triangle(start, start + 2, start + 3, UInt32(index), tag: UInt32(index + 1) << 8 | 2)
    }
    let instance = TraceInstance(
        mesh: 0, tag: 0, materialBase: 0, translation: .zero,
        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3)
    var measurements: [[String: Any]] = []
    let variants = [
        "neutral", "no-compression", "exposure-half", "exposure-double", "absorption", "scattering",
        "water", "near-water", "far-water", "glow", "bright-background", "no-sky", "history", "srgb-pigment",
    ]
    for variant in variants {
        let intensities: [Float] = variant == "neutral" ? [0.25, 0.5, 1, 2, 4, 8, 16, 32] : [1, 4, 16]
        for intensity in intensities {
            for glyphStyle in [GlyphStyle.classic, .lines] {
                let name = "\(variant)-\(intensity)-\(glyphStyle.rawValue)"
                let compression: Float = variant == "no-compression" ? 0 : 0.16
                let exposure: Float = variant == "exposure-half" ? 0.5 : (variant == "exposure-double" ? 2 : 1)
                let sky: Float = variant == "no-sky" ? 0 : 0.1
                let water = ["water", "near-water", "far-water"].contains(variant)
                let absorption = variant == "absorption" || water ? V3(0.037111, 0.018981, 0.011581) : .zero
                let scattering: Float = variant == "scattering" || water ? 0.025789 : 0
                let activePigments = variant == "srgb-pigment" ? [V3(1, 0.0508761, 0.00154799), pigments[1]] : pigments
                let background = variant == "bright-background" ? V3(0.08, 0.65, 0.65) : V3(repeating: 0.04)
                let style = ASCIICompositeStyle(
                    top: background, bottom: background, glowStrength: variant == "glow" ? 0.19 : 0, linearLight: true)
                let input = TraceScene(
                    meshes: [mesh.mesh], materials: activePigments.map { TraceMaterial(pigment: $0) },
                    compositeStyle: { style }, resolveExposure: exposure,
                    outputTransform: { outputTransform },
                    medium: absorption != .zero || scattering > 0
                        ? TraceMedium(
                            absorption: absorption, boundaryY: 2, distantLightDistance: 8, scattering: scattering)
                        : nil,
                    instances: { [instance] },
                    lighting: {
                        TraceLighting(
                            direction: V3(0, 0, 1), skyLow: V3(repeating: sky), skyHigh: V3(repeating: sky),
                            directional: V3(repeating: intensity), toneCompression: compression)
                    })
                let settings = PathTracingSettings(
                    denoise: variant == "history" ? .adaptive : .off,
                    sampling: RaytraceSampling(samples: 4, bounces: 2, seed: 7), diagnostics: true,
                    temporal: variant == "history" ? .bounded : .off)
                let tracer = try renderer.makePathTracer(input: input, settings: settings)
                _ = renderer.selectGlyphStyle(glyphStyle)
                let distance: Float = variant == "near-water" ? 2 : (variant == "far-water" ? 8 : 4)
                let camera = Camera(pos: V3(0, 0, distance), focal: distance * 10, aspect: 2, cx: 24, cy: 6)
                for _ in 0..<(variant == "history" ? 8 : 1) {
                    try waitForRaytrace(
                        renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
                }
                let layers = try readTraceDiagnostics(tracer, device: device)
                let pixels = try requireAuditPixels(readOffscreen([target], queue: queue).first)
                try writeOffscreenPNG(pixels, width: 384, height: 192, to: folder.appendingPathComponent(name + ".png"))
                var samples: [[String: Any]] = []
                for (object, col) in [18, 30].enumerated() {
                    let cell = col + 6 * metrics.cols
                    func vector(_ layer: Int) -> SIMD4<Float> {
                        layers[layer].withUnsafeBytes {
                            $0.loadUnaligned(fromByteOffset: cell * 16, as: SIMD4<Float>.self)
                        }
                    }
                    let raw = vector(6), filtered = vector(3)
                    if variant == "neutral" {
                        let measured = V3(raw.x, raw.y, raw.z) * raw.w
                        guard simd_length(measured - activePigments[object] * (intensity + sky)) < 0.00001 else {
                            throw offscreenFailure("Neutral fixture transport differs from known diffuse solution.")
                        }
                    }
                    let radiance = V3(filtered.x, filtered.y, filtered.z) * filtered.w
                    let volume = tracer.hasVolumeRadiance ? vector(layers.count - 1) : .zero
                    let exposed = exposure * radiance
                    let withVolume = exposed + exposure * V3(volume.x, volume.y, volume.z)
                    let radiancePeak = max(withVolume.x, withVolume.y, withVolume.z)
                    let postTone =
                        withVolume
                        / (outputTransform == .boundedPeak ? 1 + radiancePeak : 1 + compression * (1 + radiancePeak))
                    let bytes = Array(layers[2][cell * 4..<cell * 4 + 4])
                    let stored = V3(Float(bytes[0]), Float(bytes[1]), Float(bytes[2])) / 255
                    guard simd_length(stored - simd_clamp(postTone, .zero, V3(repeating: 1))) < 0.007 else {
                        throw offscreenFailure(
                            "Color audit prediction disagrees with production glyph storage: \(name)")
                    }
                    var mean = V3.zero, peak = V3.zero
                    for y in 96..<112 {
                        for x in (col * 8)..<(col * 8 + 8) {
                            let offset = (y * 384 + x) * 4
                            let rgb =
                                V3(Float(pixels[offset + 2]), Float(pixels[offset + 1]), Float(pixels[offset])) / 255
                            mean += rgb / 128
                            if rgb.x + rgb.y + rgb.z > peak.x + peak.y + peak.z { peak = rgb }
                        }
                    }
                    func rgb(_ value: V3) -> [Float] { [value.x, value.y, value.z] }
                    samples.append([
                        "pigment": rgb(activePigments[object]), "raw_surface": rgb(V3(raw.x, raw.y, raw.z) * raw.w),
                        "filtered_surface": rgb(radiance), "volume": rgb(V3(volume.x, volume.y, volume.z)),
                        "exposed_surface": rgb(exposed), "predicted_post_tone": rgb(postTone),
                        "stored_glyph_linear": rgb(stored), "glyph_index": bytes[3],
                        "final_cell_mean_srgb": rgb(mean), "final_ink_peak_srgb": rgb(peak),
                    ])
                }
                var measurement: [String: Any] = [
                    "name": name, "variant": variant, "intensity": intensity, "style": glyphStyle.rawValue,
                    "exposure": exposure, "compression": compression, "sky": sky,
                    "absorption": [absorption.x, absorption.y, absorption.z], "scattering": scattering,
                    "camera_z": distance, "focal": camera.focal, "seed": 7, "spp": 4, "bounces": 2,
                    "pigment_interpretation": variant == "srgb-pigment"
                        ? "Decode sRGB numeric tuple (1, 0.25, 0.02) before transport" : "Explicit linear reflectance",
                    "samples": samples,
                    "output_transform": outputTransform.rawValue,
                ]
                if outputTransform == .legacy && (variant == "neutral" || (variant == "water" && intensity == 4)) {
                    measurement["replays"] = try replayColorAudit(
                        layers: layers, tracer: tracer, metrics: metrics, exposure: exposure, compression: compression,
                        style: style, glyphStyle: glyphStyle, folder: folder, name: name,
                        target: target, pass: pass, queue: queue)
                }
                measurements.append(measurement)
            }
        }
        print("color-audit: \(variant)")
    }
    let data = try JSONSerialization.data(withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: folder.appendingPathComponent("measurements.json"))
    print("Color audit: \(measurements.count) production-backed captures in \(folder.path)")
}

private func requireAuditTexture(_ texture: MTLTexture?) throws -> MTLTexture {
    guard let texture else { throw offscreenFailure("Could not create color audit target.") }
    return texture
}

private func requireAuditPixels(_ pixels: [UInt8]?) throws -> [UInt8] {
    guard let pixels else { throw offscreenFailure("Could not read color audit target.") }
    return pixels
}
