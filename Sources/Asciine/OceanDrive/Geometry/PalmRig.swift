import simd

/// Vertices refer to explicit part IDs. The upper trunk shears about the hinge,
/// so its ring stays fixed while connected fronds follow the crown.
struct PalmRig: Decodable {
    struct Frond: Decodable {
        let part: Int
        let axis: V3
        let phase: Float
    }

    let phase: Float
    let crown, hinge: V3
    let upperTrunk: Int
    var fronds: [Frond] = []
}
