import simd

/// Ocean Drive's CPU counterpart to the center-perspective StreetVaryings in
/// Shaders/OceanDrive.metal. Clipping carries source-corner weights in view space.
/// CellBuffer interpolates the resulting attribute/z and -1/z at cell centers.
enum OceanDriveRasterInterpolation {
    typealias FaceShading = (tag: UInt32, colorA: V3, colorB: V3, colorC: V3, light: V3)
    static let preweightedAttributes: UInt8 = 128

    struct Corner {
        // View position during clipping. Grid xy and negative reciprocal forward depth after projection.
        let position, sourceWeights: V3

        func rasterVertex(shade: FaceShading, smooth: Bool) -> Vtx {
            if smooth {
                // CellBuffer interpolates attribute/z and -1/z affinely across the grid.
                let w = sourceWeights
                let inverseForwardDepth = -position.z
                let light = simd_dot(shade.light, w) * inverseForwardDepth
                let color = (shade.colorA * w.x + shade.colorB * w.y + shade.colorC * w.z) * inverseForwardDepth
                return Vtx(s: position, lum: light, p: color)
            }
            return Vtx(s: position, lum: shade.light.x, p: shade.colorA)
        }
    }

    static func project(_ a: V3, _ b: V3, _ c: V3, camera: Camera) -> [Corner] {
        // Clip in view space and carry weights relative to the original triangle's vertices.
        let points = [
            Corner(position: camera.viewPosition(a), sourceWeights: V3(1, 0, 0)),
            Corner(position: camera.viewPosition(b), sourceWeights: V3(0, 1, 0)),
            Corner(position: camera.viewPosition(c), sourceWeights: V3(0, 0, 1)),
        ]
        let near = OceanDriveScene.rasterRange.near
        let polygon: [Corner]
        if points.allSatisfy({ $0.position.z >= near }) {
            polygon = points
        } else {
            polygon = RasterPlane(z: near).clip(points, depth: { $0.position.z }) { a, b, t in
                var view = lerp(a.position, b.position, t)
                view.z = near
                return Corner(position: view, sourceWeights: lerp(a.sourceWeights, b.sourceWeights, t))
            }
        }
        // From here, x/y are grid coordinates and z is negative reciprocal forward depth.
        return polygon.map {
            var screen = camera.projectView($0.position, near: near)
            screen.z = RasterDepth.reciprocal.encode(screen.z)
            return Corner(position: screen, sourceWeights: $0.sourceWeights)
        }
    }

    /// Recovers the winning attribute by dividing by the interpolated reciprocal forward depth.
    /// Clears the transient bit so all subsequent consumers see the original material tag.
    @inline(__always)
    static func restoreAttributes(in buf: CellBuffer, at i: Int) {
        if buf.mat[i] & Self.preweightedAttributes != 0 {
            let inverseForwardDepth = -buf.depth[i]
            buf.lum[i] /= inverseForwardDepth
            buf.par[i] /= inverseForwardDepth
            buf.mat[i] &= ~Self.preweightedAttributes
        }
    }
}
