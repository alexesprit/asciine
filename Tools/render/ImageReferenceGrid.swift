import Foundation

@testable import AsciineEngine

/// Maps the production padded grid to the aspect-fitted source, in source-pixel
/// edge coordinates. All resize filters use these same complete footprints.
struct ReferenceImageMapping {
    let metrics: GridMetrics
    private let fit: CGRect
    private let factor: CGFloat

    init(source: ReferenceImage, metrics: GridMetrics) {
        self.metrics = metrics
        fit = source.fittedRect(in: metrics.targetSize)
        factor = fit.width / CGFloat(source.width)
    }

    func footprint(col: Int, row: Int) -> CGRect {
        CGRect(
            x: (CGFloat(metrics.originX) + CGFloat(col * metrics.cellW) - fit.minX) / factor,
            y: (CGFloat(metrics.originY) + CGFloat(row * metrics.cellH) - fit.minY) / factor,
            width: CGFloat(metrics.cellW) / factor, height: CGFloat(metrics.cellH) / factor)
    }
}

enum ReferenceResizeFilter: String, CaseIterable {
    case nearest, box, lanczos
}

/// Linear Float32 RGB, one pixel per character cell. Rectangular display cells
/// and padding are already represented by the mapping; consumers index directly,
/// without another aspect-fit, resize or intermediate image quantization.
struct ReferenceGridImage {
    let pixels: [SIMD3<Float>]

    init(source: ReferenceImage, mapping: ReferenceImageMapping, filter: ReferenceResizeFilter) {
        let grid = mapping.metrics
        if filter == .lanczos {
            pixels = Self.lanczos(source: source, mapping: mapping)
        } else {
            let sample = filter == .nearest ? source.sampleNearest : source.sampleBox
            pixels = (0..<(grid.cols * grid.rows)).map { index in
                sample(mapping.footprint(col: index % grid.cols, row: index / grid.cols))
            }
        }
    }

    /// Separable Lanczos3 in linear light. Downsampling widens each kernel by its
    /// source-pixel footprint; upsampling uses unit width. Normalize over the full
    /// support, including black beyond the source. Retain ringing/overshoot until
    /// the existing glyph policy and SDR presenter apply their output clamps.
    private static func lanczos(source: ReferenceImage, mapping: ReferenceImageMapping) -> [SIMD3<Float>] {
        let grid = mapping.metrics
        let horizontal = (0..<grid.cols).map { col in
            let rect = mapping.footprint(col: col, row: 0)
            return LanczosWeights(center: rect.midX, width: rect.width, count: source.width)
        }
        let vertical = (0..<grid.rows).map { row in
            let rect = mapping.footprint(col: 0, row: row)
            return LanczosWeights(center: rect.midY, width: rect.height, count: source.height)
        }
        var result = [SIMD3<Float>](repeating: .zero, count: grid.cols * grid.rows)
        // Reduce one output row at a time, keeping scratch storage at source width
        // rather than allocating an entire source-height × output-width image.
        for row in 0..<grid.rows {
            guard !vertical[row].taps.isEmpty else { continue }
            var reduced = [SIMD3<Double>](repeating: .zero, count: source.width)
            for (y, weight) in vertical[row].taps {
                for x in 0..<source.width {
                    let color = source.pixels[y * source.width + x]
                    reduced[x] += SIMD3(Double(color.x), Double(color.y), Double(color.z)) * weight
                }
            }
            for col in 0..<grid.cols {
                var color = SIMD3<Double>.zero
                for (x, weight) in horizontal[col].taps { color += reduced[x] * weight }
                result[row * grid.cols + col] = SIMD3<Float>(color)
            }
        }
        return result
    }
}

private struct LanczosWeights {
    let taps: [(Int, Double)]

    init(center: Double, width: Double, count: Int) {
        let scale = max(1, width)
        let first = Int(ceil(center - 3 * scale - 0.5))
        let last = Int(floor(center + 3 * scale - 0.5))
        guard last >= 0, first < count else { taps = []; return }
        var total = 0.0
        var samples: [(Int, Double)] = []
        for index in first...last {
            let offset = (Double(index) + 0.5 - center) / scale
            let weight = abs(offset) < 3 ? Self.sinc(offset) * Self.sinc(offset / 3) : 0
            total += weight
            if (0..<count).contains(index), weight != 0 { samples.append((index, weight)) }
        }
        taps = samples.map { ($0.0, $0.1 / total) }
    }

    private static func sinc(_ x: Double) -> Double {
        abs(x) < 1e-12 ? 1 : sin(.pi * x) / (.pi * x)
    }
}
