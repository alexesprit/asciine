struct ReefTracePigments {
    var anemone: Float = 1
    var anemoneBody: Float = 1
    var anemoneTip: Float = 1
    var sandScale: Float = 1
    var sandWarmth: Float = 1
    var fishChroma: Float = 1
    var coral: Float = 1
    var clam: Float = 1

    func apply(to source: [TraceMaterial], meshes: [TraceMesh]) -> [TraceMaterial] {
        var scales: [Int: Float] = [:]
        var fish: Set<Int> = []
        var arms: Set<Int> = []
        var sand: Set<Int> = []
        for (index, mesh) in meshes.enumerated() {
            for face in mesh.faces {
                let slot = Int(face.material)
                let owner = face.tag >> 8
                if index == 0 && owner == 1 { fish.insert(slot) }
                if index == 0 && owner >= 100 {
                    scales[slot] = anemone
                    arms.insert(slot)
                }
                if index == 0 && (20..<100).contains(owner) { scales[slot] = coral }
                if index == 7 && owner == 99 { scales[slot] = anemone * anemoneBody }
                if index == 1 {
                    scales[slot] = sandScale
                    sand.insert(slot)
                }
                if (2...4).contains(index) { scales[slot] = clam }
            }
        }
        let body = arms.min().map { source[$0].pigment } ?? .zero
        let tip = arms.max().map { source[$0].pigment } ?? body
        let span = tip - body
        let lengthSquared = span.x * span.x + span.y * span.y + span.z * span.z
        return source.enumerated().map { index, material in
            var pigment = material.pigment * (scales[index] ?? 1)
            if arms.contains(index) {
                let delta = material.pigment - body
                let t =
                    lengthSquared > 0
                    ? clampf((delta.x * span.x + delta.y * span.y + delta.z * span.z) / lengthSquared, 0, 1) : 0
                pigment *= lerp(anemoneBody, anemoneTip, t)
            }
            if sand.contains(index) {
                pigment *= lerp(V3(repeating: 1), V3(1.3, 1.15, 0.72), clampf(sandWarmth - 1, 0, 1))
            }
            if fish.contains(index), pigment.x > 1.4 * pigment.y, pigment.x > 2 * pigment.z {
                pigment *= V3(1, fishChroma, fishChroma)
            }
            return TraceMaterial(
                pigment: V3(min(1, pigment.x), min(1, pigment.y), min(1, pigment.z)),
                reflection: material.reflection, twoSided: material.twoSided, emission: material.emission,
                glyph: material.glyph, thinTransmission: material.thinTransmission)
        }
    }
}
