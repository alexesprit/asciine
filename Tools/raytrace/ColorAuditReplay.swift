import AsciineRenderToolSupport
import Foundation
import Metal
import simd

@testable import AsciineEngine

/// Replays measured transport through the production presenter; candidate curves do not change the engine.
func replayColorAudit(
    layers: [[UInt8]], tracer: PathTracer, metrics: GridMetrics, exposure: Float, compression: Float,
    style: ASCIICompositeStyle, glyphStyle: GlyphStyle, folder: URL, name: String,
    target: MTLTexture, pass: MTLRenderPassDescriptor, queue: MTLCommandQueue,
    cellSize: SIMD2<Int> = SIMD2(8, 16), sampleCells: [Int]? = nil
) throws -> [[String: Any]] {
    guard style.glowStrength == 0 else {
        throw offscreenFailure("Color-only replay requires glow disabled; candidate glow seeds are not regenerated.")
    }
    let device = target.device
    let presenter = try ASCIIPresenter(device: device, pixelFormat: .bgra8Unorm)
    presenter.resizeAtlas(cw: cellSize.x, ch: cellSize.y)
    guard presenter.selectGlyphStyle(glyphStyle) else { throw offscreenFailure("Replay atlas unavailable.") }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba32Float, width: metrics.cols, height: metrics.rows, mipmapped: false)
    descriptor.usage = .shaderRead
    guard let cells = device.makeTexture(descriptor: descriptor) else { throw offscreenFailure("No replay cells.") }
    var measurements: [[String: Any]] = []
    for mode in ["bounded-peak", "peak-fit", "hdr-storage-only"] {
        var mapped: [SIMD4<Float>] = []
        for cell in 0..<(metrics.cols * metrics.rows) {
            func vector(_ layer: Int) -> SIMD4<Float> {
                layers[layer].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 16, as: SIMD4<Float>.self) }
            }
            let surface = vector(3)
            let volume = tracer.hasVolumeRadiance ? vector(layers.count - 1) : .zero
            let exposed =
                exposure * (V3(surface.x, surface.y, surface.z) * surface.w + V3(volume.x, volume.y, volume.z))
            let peak = max(exposed.x, exposed.y, exposed.z)
            let legacy = exposed / (1 + compression * (1 + peak))
            let color: V3
            switch mode {
            case "bounded-peak": color = exposed / (1 + peak)
            case "peak-fit": color = legacy / max(1, max(legacy.x, legacy.y, legacy.z))
            default: color = legacy
            }
            let stored = mode == "hdr-storage-only" ? color : (color * 255).rounded(.down) / 255
            mapped.append(SIMD4(stored, Float(layers[2][cell * 4 + 3]) / 255))
        }
        mapped.withUnsafeBytes {
            cells.replace(
                region: MTLRegionMake2D(0, 0, metrics.cols, metrics.rows), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: metrics.cols * 16)
        }
        try mapped.withUnsafeBytes {
            try Data($0).write(to: folder.appendingPathComponent(name + "-" + mode + ".cells.f32"))
        }
        guard let command = queue.makeCommandBuffer(),
            presenter.encode(
                ASCIIGridTextures(cells: cells, glow: tracer.grid.glow), style: style, coverage: tracer.coverage,
                origin: .zero, cellSize: cellSize, targetSize: CGSize(width: target.width, height: target.height),
                command: command, pass: pass, timings: nil)
        else { throw offscreenFailure("Could not encode color replay.") }
        command.commit()
        try waitForRaytrace(command)
        guard let pixels = try readOffscreen([target], queue: queue).first else {
            throw offscreenFailure("No color replay pixels.")
        }
        try Data(pixels).write(to: folder.appendingPathComponent(name + "-" + mode + ".bgra8"))
        try writeOffscreenPNG(
            pixels, width: target.width, height: target.height,
            to: folder.appendingPathComponent(name + "-" + mode + ".png"))
        let samples = (sampleCells ?? [18 + 6 * metrics.cols, 30 + 6 * metrics.cols]).map { cell -> [String: Any] in
            let col = cell % metrics.cols, row = cell / metrics.cols
            let value = mapped[cell]
            var mean = V3.zero, ink = V3.zero
            for y in (row * cellSize.y)..<((row + 1) * cellSize.y) {
                for x in (col * cellSize.x)..<((col + 1) * cellSize.x) {
                    let i = (y * target.width + x) * 4
                    let rgb = V3(Float(pixels[i + 2]), Float(pixels[i + 1]), Float(pixels[i])) / 255
                    mean += rgb / Float(cellSize.x * cellSize.y)
                    if rgb.x + rgb.y + rgb.z > ink.x + ink.y + ink.z { ink = rgb }
                }
            }
            return [
                "mapped_linear": [value.x, value.y, value.z], "mean_srgb": [mean.x, mean.y, mean.z],
                "ink_srgb": [ink.x, ink.y, ink.z],
            ]
        }
        measurements.append(["mode": mode, "samples": samples])
    }
    return measurements
}
