import QuartzCore

let explicitGlyphBit: UInt8 = 0x80

final class CPUGrid {
    let buf: CellBuffer
    private var cols: Int { buf.cols }
    private var rows: Int { buf.rows }
    /// Byte representation of `ASCIIGridTextures.cells` for SDR texture upload.
    private(set) var cells: [UInt8]
    /// soft light around the characters, rgba per cell
    private(set) var glow: [UInt8]
    /// Extended-range (HDR/EDR) cells and glow as half-float RGBA per cell, filled by
    /// `pack` when HDR is active. Unclamped so highlights survive to the float
    /// grid textures and the EDR composite.
    private(set) var hdrCells: [Float16] = []
    private(set) var hdrGlow: [Float16] = []

    private var glowA: [V3]
    private var glowB: [V3]

    private let emission: ((UInt8, V3) -> Float)?

    init(
        cols: Int, rows: Int, depth: RasterDepth = .linear, range: RasterRange = RasterRange(),
        emission: ((UInt8, V3) -> Float)? = nil
    ) {
        self.emission = emission
        buf = CellBuffer(cols: cols, rows: rows, depth: depth, range: range)
        cells = [UInt8](repeating: 0, count: cols * rows * 4)
        glow = [UInt8](repeating: 0, count: cols * rows * 4)
        glowA = [V3](repeating: .zero, count: cols * rows)
        glowB = glowA
    }

    func drawHUD(_ text: String, row: Int, styled: Bool = false) {
        var col = 4
        let tint = V3(0.50, 0.55, 0.63)
        for b in text.utf8 {
            if col >= cols - 1 { break }
            let i = row * cols + col
            cells[i * 4] = UInt8(tint.x * 255)
            cells[i * 4 + 1] = UInt8(tint.y * 255)
            cells[i * 4 + 2] = UInt8(tint.z * 255)
            cells[i * 4 + 3] = b > 32 && b < 127 ? (b - 32) | (styled ? explicitGlyphBit : 0) : 0
            if !hdrCells.isEmpty {
                for channel in 0..<4 {
                    hdrCells[i * 4 + channel] = Float16(Float(cells[i * 4 + channel]) / 255)
                }
            }
            col += 1
        }
    }

    @inline(__always) private func ink(_ g: UInt8) -> Float {
        switch g {
        case 0, 32: return 0
        case 46, 44, 39, 96: return 0.3  // . , ' `
        case 45, 95, 58, 59, 47, 92, 124, 40, 41, 43, 61, 42: return 0.6
        default: return 1
        }
    }

    func pack(
        compactGlow: Bool, measure: Bool, profile: CPUFrameProfile?, preserveExplicitGlyphs: Bool = false,
        hdr: Bool = false, clampHDRGlow: Bool = false
    ) -> CFTimeInterval {
        let packingStart = profile != nil ? threadCPUTime() : 0
        let n = cols * rows
        if hdr && hdrCells.count != n * 4 {
            hdrCells = [Float16](repeating: 0, count: n * 4)
            hdrGlow = [Float16](repeating: 0, count: n * 4)
        }
        for i in 0..<n {
            let source = buf.glyph[i]
            let g = source & ~explicitGlyphBit
            let atlasFlag = preserveExplicitGlyphs ? source & explicitGlyphBit : 0
            let c = buf.color[i]
            cells[i * 4] = UInt8(clamp01(c.x) * 255)
            cells[i * 4 + 1] = UInt8(clamp01(c.y) * 255)
            cells[i * 4 + 2] = UInt8(clamp01(c.z) * 255)
            cells[i * 4 + 3] = g > 32 && g < 127 ? (g - 32) | atlasFlag : 0
            let seed = c * (emission?(buf.mat[i], c) ?? ink(g))
            glowA[i] = seed
        }
        if hdr {
            for i in 0..<n {
                let c = buf.color[i]
                hdrCells[i * 4] = Float16(c.x)
                hdrCells[i * 4 + 1] = Float16(c.y)
                hdrCells[i * 4 + 2] = Float16(c.z)
                // Alpha is the atlas byte normalized for float texture storage.
                hdrCells[i * 4 + 3] = Float16(Float(cells[i * 4 + 3]) / 255.0)
            }
        }
        // blur: wide across, narrow down (cells are twice as tall as wide)
        let blurStart = measure ? CACurrentMediaTime() : 0
        let blurCPUStart = profile != nil ? threadCPUTime() : 0
        if compactGlow {
            blurH(&glowA, &glowB, 2)
            blurV(&glowB, &glowA, 1)
        } else {
            blurH(&glowA, &glowB, 3)
            blurH(&glowB, &glowA, 2)
            blurV(&glowA, &glowB, 1)
            blurV(&glowB, &glowA, 1)
        }
        let blurCPUEnd = profile != nil ? threadCPUTime() : 0
        let blurTime = measure ? CACurrentMediaTime() - blurStart : 0
        for i in 0..<n {
            let c = glowA[i]
            glow[i * 4] = UInt8(clamp01(c.x) * 255)
            glow[i * 4 + 1] = UInt8(clamp01(c.y) * 255)
            glow[i * 4 + 2] = UInt8(clamp01(c.z) * 255)
            glow[i * 4 + 3] = 255
        }
        if hdr {
            for i in 0..<n {
                let c = glowA[i]
                let color = clampHDRGlow ? V3(min(c.x, 1), min(c.y, 1), min(c.z, 1)) : c
                hdrGlow[i * 4] = Float16(color.x)
                hdrGlow[i * 4 + 1] = Float16(color.y)
                hdrGlow[i * 4 + 2] = Float16(color.z)
                hdrGlow[i * 4 + 3] = 1
            }
        }
        if let profile {
            profile.glow += blurCPUEnd - blurCPUStart
            profile.preparation += blurCPUStart - packingStart + (threadCPUTime() - blurCPUEnd)
        }
        return blurTime
    }

    private func blurH(_ src: inout [V3], _ dst: inout [V3], _ rad: Int) {
        let k = 1 / Float(2 * rad + 1)
        for r in 0..<rows {
            let o = r * cols
            var sum = V3.zero
            for c in -rad...rad { sum += src[o + min(max(c, 0), cols - 1)] }
            for c in 0..<cols {
                dst[o + c] = sum * k
                sum += src[o + min(c + rad + 1, cols - 1)] - src[o + max(c - rad, 0)]
            }
        }
    }

    private func blurV(_ src: inout [V3], _ dst: inout [V3], _ rad: Int) {
        let k = 1 / Float(2 * rad + 1)
        for c in 0..<cols {
            var sum = V3.zero
            for r in -rad...rad { sum += src[min(max(r, 0), rows - 1) * cols + c] }
            for r in 0..<rows {
                dst[r * cols + c] = sum * k
                sum += src[min(r + rad + 1, rows - 1) * cols + c] - src[max(r - rad, 0) * cols + c]
            }
        }
    }

    /// The frame as plain text (for tests and curiosity).
    func text() -> String {
        var out = ""
        for r in 0..<rows {
            var line = [UInt8]()
            for c in 0..<cols {
                line.append((cells[(r * cols + c) * 4 + 3] & ~explicitGlyphBit) + 32)
            }
            out += String(decoding: line, as: UTF8.self) + "\n"
        }
        return out
    }
}
