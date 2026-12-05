import simd

/// Metres, Y up. Traffic travels along X, hotel doors face +Z.
struct OceanDriveGeometry {
    struct Vertex: Equatable {
        let position, normal, pigment: V3
        let tag: UInt32
    }

    enum Finish: UInt8 {
        case paving = 2, stucco, glass, window, neon, bark, paint, frond, tailLamp, canopyLamp

        var isTwoSided: Bool { self == .frond }
    }

    struct CarMesh {
        let vertices, indices: Range<Int>
        let radius: Float
    }
    static let west: Float = -24, east: Float = 68, crest: Float = 44
    static let downhillGrade: Float = 0.24, wheelbase: Float = 2.66, nose: Float = 2.11
    static let trafficSettings = TrafficSettings(
        lanes: [
            TrafficLane(entry: east, exit: west, lateral: 4, arrivalTicks: 150...380),
            TrafficLane(entry: west, exit: east, lateral: 7.5, arrivalTicks: 150...380),
        ],
        vehicleLengths: vehicleLengths,
        desiredSpeeds: 3.6...8.2, entrySpeed: 3, acceleration: 1.5, comfortBraking: 2.8,
        clearance: 1.6, headway: 1.1, gapResponse: 0.55, laneCapacity: 8)

    static func roadHeight(at x: Float) -> Float { -max(0, x - crest) * downhillGrade }

    static let firstCarOwner: UInt32 = 64
    private(set) var vertices: [Vertex] = []
    private(set) var indices: [UInt32] = []
    private(set) var palms: [PalmRig] = []
    private(set) var carMeshes: [CarMesh] = []
    private var owner: UInt32 = 1

    init(seed: UInt64, traffic: Bool = true) {
        var random = RNG(seed &* 0xD6E8_FEB8_6659_FD93)
        let west = traffic ? Self.west - 3 : -18
        quad(
            V3(west, 0, 15), V3(Self.crest, 0, 15), V3(Self.crest, 0, -2), V3(west, 0, -2), rgb(63, 68, 100),
            .paving)
        if traffic {
            // On wide displays the far lane vanishes naturally over the crest.
            let crest = Self.crest, end = Self.east + 3
            let height = Self.roadHeight(at: end)
            quad(
                V3(crest, 0, 15), V3(end, height, 15), V3(end, height, -2), V3(crest, 0, -2), rgb(63, 68, 100), .paving)
        }
        owner = 2
        box(V3(-18, -0.04, -1), V3(44, 0.18, 2.25), rgb(135, 124, 148))
        let median = (Self.trafficSettings.lanes[0].lateral + Self.trafficSettings.lanes[1].lateral) / 2
        for x in stride(from: -16, through: 40, by: 4) {
            quad(
                V3(Float(x), 0.014, median + 0.08), V3(Float(x + 2), 0.014, median + 0.08),
                V3(Float(x + 2), 0.014, median - 0.08), V3(Float(x), 0.014, median - 0.08), rgb(244, 191, 91), .paint)
        }
        let walls = [rgb(178, 121, 159), rgb(102, 169, 178), rgb(189, 147, 121), rgb(132, 138, 186)]
        let tubes = [rgb(255, 62, 152), rgb(65, 247, 229), rgb(255, 176, 79), rgb(242, 107, 172)]
        for i in 0..<4 {
            owner = UInt32(10 + i)
            hotel(x: Float(i * 10 - 6), floors: [3, 2, 4, 3][i], wall: walls[i], tube: tubes[i], random: &random)
        }
        for (i, x) in [-3, 5, 17, 26, 35].enumerated() {
            owner = UInt32(30 + i)
            palm(x: Float(x), height: random.range(6.2, 7.8), phase: random.range(0, TAU))
        }
        for i in 0..<8 {
            owner = UInt32(50 + i)
            let x = Float(i * 4 + 6)
            box(V3(x, 0, -11), V3(x + 3.3, random.range(6, 11), -8), rgb(70, 73, 112))
        }
        if traffic {
            owner = Self.firstCarOwner
            carMeshes = buildCarMeshes()
        }
    }

    mutating func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, _ color: V3, _ finish: Finish) {
        let normal = norm(simd_cross(b - a, c - a))
        let base = UInt32(vertices.count)
        for point in [a, b, c, d] {
            vertices.append(
                Vertex(position: point, normal: normal, pigment: color, tag: owner << 8 | UInt32(finish.rawValue)))
        }
        indices += [base, base + 1, base + 2, base, base + 2, base + 3]
    }

    mutating func box(_ lo: V3, _ hi: V3, _ color: V3, _ finish: Finish = .stucco) {
        let a = V3(lo.x, lo.y, hi.z), b = V3(hi.x, lo.y, hi.z), c = V3(hi.x, lo.y, lo.z)
        let lift = V3(0, hi.y - lo.y, 0)
        quad(a, b, b + lift, a + lift, color, finish)
        quad(b, c, c + lift, b + lift, color, finish)
        quad(c, lo, lo + lift, c + lift, color, finish)
        quad(lo, a, a + lift, lo + lift, color, finish)
        quad(a + lift, b + lift, c + lift, lo + lift, color, finish)
    }

    private mutating func hotel(x: Float, floors: Int, wall: V3, tube: V3, random: inout RNG) {
        let h = Float(floors) * 1.35 + 1.8
        box(V3(x, 0, -4), V3(x + 9.5, h, 0), wall)
        box(V3(x + 1, h, -3.6), V3(x + 8, h + 0.35, -0.3), wall)
        let fin = x + (floors == 2 ? 2 : 6)
        box(V3(fin, 0.18, -1), V3(fin + 1.45, h + 0.9, 0.3), wall * 1.15)
        if floors == 2 {
            // A sunrise marquee in concentric enamel and tube arcs.
            let center = V3(fin + 0.72, h + 0.55, 0.49)
            for step in 0..<16 {
                let a = Float(step) * .pi / 16, b = Float(step + 1) * .pi / 16
                let start = V3(cos(a), sin(a), 0), end = V3(cos(b), sin(b), 0)
                quad(
                    center + start * 2.1, center + end * 2.1, center + end * 0.85, center + start * 0.85, wall, .stucco)
                let lip = center + V3(0, 0, 0.02)
                quad(lip + start * 2.1, lip + end * 2.1, lip + end * 1.91, lip + start * 1.91, tube, .neon)
            }
        }
        for i in 0..<3 {
            let dx = fin + 0.24 + Float(i) * 0.43
            box(V3(dx, 2.12, 0.3), V3(dx + 0.14, h + 1.35 - Float(abs(i - 1)) * 0.42, 0.45), tube, .neon)
        }
        for level in 0..<floors {
            let y = 2.2 + 1.35 * Float(level)
            for col in 0..<8 {
                let left = x + 0.32 + Float(col) * 1.15
                let lit = random.uni() < 0.56
                box(
                    V3(left, y, 0), V3(left + 0.84, y + 0.75, 0.05),
                    lit ? rgb(252, 180, 116) : rgb(59, 76, 107), lit ? .window : .glass)
            }
            box(V3(x - 0.1, y - 0.2, -0.45), V3(x + 9.6, y - 0.04, 0.22), wall * 1.22)
        }
        box(V3(x + 0.3, 0.18, 0), V3(x + 9.2, 1.62, 0.11), rgb(61, 91, 111), .glass)
        for col in 0..<6 {
            let left = x + 0.4 + Float(col) * 1.68
            box(V3(left, 0.18, 0.11), V3(left + 0.23, 1.68, 0.18), wall)
        }
        box(V3(x, 1.64, -0.1), V3(x + 9.4, 1.97, 1.05), lerp(wall, tube, 0.45))
        box(V3(x, 1.78, 1.05), V3(x + 9.4, 1.92, 1.09), tube, .canopyLamp)
    }

    private mutating func palm(x: Float, height: Float, phase: Float) {
        let bark = rgb(153, 115, 96), leaf = rgb(84, 166, 131)
        let crown = V3(x + 0.48, height, 1.68)
        let base = V3(x, 0.18, crown.z)
        // Split the original tapered trunk at the bend, preserving its rest silhouette.
        let hinge = lerp(base, crown, 0.49)
        let radius = lerp(0.16, 0.09, 0.49)
        func trunkSection(_ lo: V3, _ hi: V3, _ bottom: Float, _ top: Float) {
            for i in 0..<6 {
                let angle = Float(i) * TAU / 6
                let a = V3(cos(angle), 0, sin(angle))
                let b = V3(cos(angle + TAU / 6), 0, sin(angle + TAU / 6))
                quad(lo + b * bottom, lo + a * bottom, hi + a * top, hi + b * top, bark, .bark)
            }
        }
        trunkSection(base, hinge, 0.16, radius)
        let upperStart = vertices.count
        trunkSection(hinge, crown, radius, 0.09)
        var rig = PalmRig(phase: phase, crown: crown, hinge: hinge, upperTrunk: upperStart..<vertices.count)
        for i in 0..<9 {
            let angle = phase + Float(i) * TAU / 9
            let dir = V3(cos(angle), 0, sin(angle))
            let width = V3(-dir.z, 0, dir.x) * 0.22 + V3(0, 0.12, 0)
            let rise = Float(i % 3) * 0.34
            func point(_ t: Float) -> V3 {
                crown + dir * (2.5 * t) + V3(0, (3.6 + rise) * t - (4.4 - rise) * t * t, 0)
            }
            let first = vertices.count
            for step in 0..<5 {
                let a = Float(step) / 5, b = a + 0.2
                let start = width * (0.12 + sin(.pi * a)), end = width * (0.12 + sin(.pi * b))
                quad(point(a) - start, point(b) - end, point(b) + end, point(a) + start, leaf, .frond)
            }
            rig.fronds.append(.init(vertices: first..<vertices.count, axis: V3(-dir.z, 0, dir.x), phase: angle))
        }
        palms.append(rig)
    }
}
