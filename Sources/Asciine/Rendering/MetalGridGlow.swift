import Metal

struct MetalGridGlow {
    private static let compactSteps: [SIMD2<Int32>] = [SIMD2(2, 0), SIMD2(0, -1)]
    private static let fullSteps: [SIMD2<Int32>] = [SIMD2(3, 0), SIMD2(2, 0), SIMD2(0, 1), SIMD2(0, -1)]

    let seed, scratch, output: MTLTexture

    static func steps(compact: Bool) -> [SIMD2<Int32>] { compact ? compactSteps : fullSteps }

    /// Binds a blur step. `clampFinal` makes the final output step clamp to [0,1]
    /// in HDR/EDR mode (reproduces the SDR glow clamp at zero extended gain).
    func bind(
        _ directionAndRadius: SIMD2<Int32>, index: Int, final: Bool, clampFinal: Bool,
        on encoder: MTLComputeCommandEncoder
    ) {
        var step = directionAndRadius
        let startsFromSeed = index.isMultiple(of: 2)
        var clamp = clampFinal ? 1 : 0
        encoder.setBytes(&step, length: MemoryLayout<SIMD2<Int32>>.size, index: 0)
        encoder.setBytes(&clamp, length: MemoryLayout<UInt32>.size, index: 2)
        encoder.setTexture(startsFromSeed ? seed : scratch, index: 0)
        encoder.setTexture(final ? output : (startsFromSeed ? scratch : seed), index: 1)
    }
}
