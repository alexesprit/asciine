import simd

/// Each range indexes immutable rest vertices. Bend is a shear about the hinge:
/// its ring stays fixed and the upper ring follows the crown without opening seams.
struct PalmRig {
    struct Frond {
        let vertices: Range<Int>
        let axis: V3
        let phase: Float
    }

    let phase: Float
    let crown, hinge: V3
    let upperTrunk: Range<Int>
    var fronds: [Frond] = []

    var movingVertices: Range<Int> {
        upperTrunk.lowerBound..<(fronds.last?.vertices.upperBound ?? upperTrunk.upperBound)
    }
}
