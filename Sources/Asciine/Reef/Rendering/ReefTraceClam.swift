import simd

enum ReefTraceClam {
    static func shell(upper: Bool, material: (TraceMaterial) -> UInt32) -> TraceMesh {
        let pale = upper ? rgb(188, 150, 123) : rgb(151, 118, 99)
        let dark = upper ? rgb(93, 65, 70) : rgb(69, 51, 61)
        let rim = material(TraceMaterial(pigment: pale, twoSided: true))
        let rib = material(TraceMaterial(pigment: lerp(dark, pale, 0.62), twoSided: true))
        let groove = material(TraceMaterial(pigment: dark, twoSided: true))
        let segments = 64, radial = 9
        func point(_ angle: Float, _ q: Float) -> V3 {
            let lip = ReefClamShape.lipPoint(angle)
            let ridge: Float = upper ? 0.10 : -0.08
            let hinge = V3(lip.x * 0.56, 0, 0)
            let arch = ridge * (lip.z / 0.52) * sin(.pi * q)
            return lerp(hinge, lip, q) + V3(0, arch, 0)
        }
        var geometry = ReefTraceMesh()
        for j in 0...radial {
            let q = Float(j) / Float(radial)
            for i in 0...segments {
                let a = Float(i) / Float(segments) * .pi
                let tangent = point(min(.pi, a + 0.001), q) - point(max(0, a - 0.001), q)
                let across = point(a, min(1, q + 0.001)) - point(a, max(0, q - 0.001))
                let normal = norm(simd_cross(tangent, across), V3(0, 1, 0))
                _ = geometry.add(point(a, q), normal)
            }
        }
        for j in 0..<radial {
            for i in 0..<segments {
                let a = UInt32(j * (segments + 1) + i), c = a + UInt32(segments + 1)
                let slot = j == radial - 1 ? rim : (i % 4 <= 1 ? rib : groove)
                geometry.triangle(a, a + 1, c, slot)
                geometry.triangle(a + 1, c + 1, c, slot)
            }
        }
        return geometry.mesh
    }

    static func mantle(material: (TraceMaterial) -> UInt32) -> TraceMesh {
        let accent = material(TraceMaterial(pigment: rgb(87, 216, 206), twoSided: true))
        let base = material(TraceMaterial(pigment: rgb(44, 121, 151), twoSided: true))
        var geometry = ReefTraceMesh()
        let center = geometry.add(V3(0, 0.018, 0.20), V3(0, 1, 0))
        for i in 0...48 {
            let a = Float(i) * .pi / 48
            let reach = sin(a)
            _ = geometry.add(V3(0.42 * cos(a), 0.045 + 0.023 * cos(a * 16) * reach, 0.46 * reach), V3(0, 1, 0))
        }
        for i: UInt32 in 1...48 {
            geometry.triangle(center, i + 1, i, i % 6 <= 1 ? accent : base)
        }
        return geometry.mesh
    }
}
