#if SWIFT_PACKAGE
@testable import AsciineEngine
#endif

/// Raster tags are R32Uint: material U8, owner U16 in bits 8–23, then an unused byte.
/// Readback preserves native little-endian byte order; this is not the trace material layout.
package func rasterOwner(_ bytes: [UInt8], cell: Int) -> UInt16 {
    UInt16(bytes[cell * 4 + 1]) | UInt16(bytes[cell * 4 + 2]) << 8
}

package func spheresOwnerChanges(_ cpu: [UInt16], tags: [UInt8]) -> Int {
    cpu.indices.filter { cpu[$0] != rasterOwner(tags, cell: $0) }.count
}

/// Accept silhouette disagreements only when either owner occurs in the other's 3×3 neighborhood.
package func spanningOwnerTouchesEdge(_ cpu: [UInt16], tags: [UInt8], cell: Int, cols: Int, rows: Int) -> Bool {
    let gpu = rasterOwner(tags, cell: cell)
    return (-1...1).contains { dy in
        (-1...1).contains { dx in
            let x = cell % cols + dx, y = cell / cols + dy
            guard (0..<cols).contains(x), (0..<rows).contains(y) else { return false }
            return cpu[y * cols + x] == gpu || rasterOwner(tags, cell: y * cols + x) == cpu[cell]
        }
    }
}

/// Attributes are undefined without coverage. Covered raster depth (encoded and decoded)
/// and shaded lighting must be finite, independently of owner matches and mismatch budgets.
package func validateRasterSample(material: UInt8, rawDepth: Float, depth: Float, lighting: Float) throws {
    guard material != 0 else { return }
    guard rawDepth.isFinite, depth.isFinite else { throw offscreenFailure("Non-finite depth in a covered cell.") }
    guard material == 1 || lighting.isFinite else { throw offscreenFailure("Non-finite lighting in a shaded cell.") }
}

package func parityDelta(_ a: Float, _ b: Float) throws -> Float {
    guard a.isFinite, b.isFinite else { throw offscreenFailure("Non-finite parity sample.") }
    return abs(a - b)
}
