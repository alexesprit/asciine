import Foundation
import simd

struct ReefTraceFish {
    let mesh: TraceMesh
    let recipes: [SIMD4<Float>]
    let dorsalRays: Int
    let analRays: Int

    init(sunlit: Bool, material: (TraceMaterial) -> UInt32) {
        var geometry = ReefTraceMesh()
        var recipes: [SIMD4<Float>] = []

        func calibratedPigment(_ color: V3) -> V3 {
            // Bring the warm raster swatches toward linear reflectance while keeping the bars and rim colors.
            guard sunlit, color.x > 1.4 * color.y, color.x > 2 * color.z else { return color }
            func linear(_ value: Float) -> Float {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return lerp(color, V3(linear(color.x), linear(color.y), linear(color.z)), 0.84)
        }

        func vertex(_ recipe: SIMD4<Float>, position: V3 = .zero, normal: V3 = V3(1, 0, 0)) -> UInt32 {
            recipes.append(recipe)
            return geometry.add(position, normal)
        }

        // Resolve the color in unbent coordinates. Extra rings preserve the
        // narrow dark edges of the white bars when stored as face materials.
        let rings = 73, sides = 40
        let nose = vertex(SIMD4(0, 0, 0, 0), position: V3(0.5, 0, 0))
        for i in 1..<rings {
            let s = pow(Float(i) / Float(rings - 1), 1.25)
            for j in 0..<sides {
                let a = Float(j) / Float(sides) * TAU
                let cosine = cos(a)
                let rest = V3(
                    0.5 - s, Fish.halfHeight(s) * sin(a),
                    Fish.halfWidth(s) * (cosine < 0 ? -1 : 1) * pow(abs(cosine), 1.25))
                _ = vertex(SIMD4(0, s, a, 0), position: rest)
            }
        }

        func ring(_ i: Int, _ j: Int) -> UInt32 { UInt32(1 + (i - 1) * sides + j % sides) }
        var skinSlots: [V3: UInt32] = [:]
        func skinTriangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
            let center =
                (geometry.vertices[Int(a)].position + geometry.vertices[Int(b)].position
                    + geometry.vertices[Int(c)].position) / 3
            let skin = Fish.skin(center)
            // Quantize the underlying gradient to avoid a different material
            // record for every triangle. The bands and eyes retain their colors.
            let pigment = (calibratedPigment(skin.color) * 63).rounded(.toNearestOrAwayFromZero) / 63
            let glyph: TraceGlyph =
                switch skin.mark {
                case 1: .fixed(ch("0"))
                case 2: .fixed(ch("@"))
                case 4: .fixed(ch("_"))
                default: .ramp
                }
            let slot: UInt32
            if let existing = skinSlots[pigment] {
                slot = existing
            } else {
                slot = material(TraceMaterial(pigment: pigment, glyph: glyph))
                skinSlots[pigment] = slot
            }
            geometry.triangle(a, b, c, slot, tag: 0x102)
        }

        for j in 0..<sides {
            skinTriangle(nose, ring(1, j + 1), ring(1, j))
            for i in 1..<(rings - 1) {
                let a = ring(i, j), b = ring(i, j + 1), c = ring(i + 1, j), d = ring(i + 1, j + 1)
                skinTriangle(a, b, c)
                skinTriangle(b, d, c)
            }
        }
        let tail = vertex(SIMD4(2, 1, 0, 0), position: V3(-0.5, 0, 0), normal: V3(-1, 0, 0))
        for j in 0..<sides {
            skinTriangle(tail, ring(rings - 1, j), ring(rings - 1, j + 1))
        }

        // Dorsal, anal, left pelvic and pectoral, right pelvic and pectoral, tail.
        let rayCounts = [26, 14, 6, 10, 6, 10, 21], steps = 7
        var firstRay = 0
        for (fin, count) in rayCounts.enumerated() {
            let fan = (2...5).contains(fin)
            let start = UInt32(recipes.count)
            if fan { _ = vertex(SIMD4(1, Float(firstRay + count / 2), 0, 1)) }
            for j in 0..<count {
                for k in (fan ? 1 : 0)...steps {
                    let side: Float = j == count - 1 ? -1 : 1
                    _ = vertex(SIMD4(1, Float(firstRay + j), Float(k) / Float(steps), side))
                }
            }
            func finIndex(_ j: Int, _ k: Int) -> UInt32 {
                if fan { return k == 0 ? start : start + UInt32(j * steps + k) }
                return start + UInt32(j * (steps + 1) + k)
            }
            for k in 0..<steps {
                let q = (Float(k) + 0.5) / Float(steps)
                let pigment = calibratedPigment(Fish.finColor(q)) * ([1, 2, 4].contains(fin) ? 0.82 : 1)
                let slot = material(TraceMaterial(pigment: pigment, twoSided: true, thinTransmission: 0.32))
                for j in 0..<(count - 1) {
                    let a = finIndex(j, k), b = finIndex(j + 1, k)
                    let c = finIndex(j, k + 1), d = finIndex(j + 1, k + 1)
                    if a != b { geometry.triangle(a, b, c, slot, tag: 0x102) }
                    geometry.triangle(b, d, c, slot, tag: 0x102)
                }
            }
            firstRay += count
        }

        // Raised iris and pupil keep the eye legible in front and oblique views.
        let eyeS = 0.5 - Fish.eyeAt.x
        let eyeHeight = Fish.halfHeight(eyeS)
        let eyeSide = Fish.halfWidth(eyeS) * pow(1 - pow(Fish.eyeAt.y / eyeHeight, 2), 0.625) + 0.024
        let iris = material(TraceMaterial(pigment: Fish.eyeTint, glyph: .fixed(ch("0"))))
        let pupil = material(TraceMaterial(pigment: Fish.pupilTint, glyph: .fixed(ch("@"))))
        func eye(_ center: V3, _ radius: V3, _ slot: UInt32) {
            let start = UInt32(recipes.count)
            for point in SphereMesh.sphere.vertices {
                _ = vertex(
                    SIMD4(2, eyeS, 0, 0), position: center + point.position * radius,
                    normal: simd_normalize(point.normal / radius))
            }
            let indices = SphereMesh.sphere.indices
            for i in stride(from: 0, to: indices.count, by: 3) {
                geometry.triangle(start + indices[i], start + indices[i + 1], start + indices[i + 2], slot, tag: 0x102)
            }
        }
        for side: Float in [-1, 1] {
            eye(Fish.eyeAt + V3(0, 0, side * eyeSide), V3(0.041, 0.044, 0.023), iris)
            eye(Fish.eyeAt + V3(0.006, 0, side * (eyeSide + 0.018)), V3(0.022, 0.023, 0.012), pupil)
        }

        mesh = geometry.mesh
        self.recipes = recipes
        dorsalRays = rayCounts[0]
        analRays = rayCounts[1]
    }
}
