import Foundation
import simd

extension OceanDriveGeometry {
    private struct Body {
        let asset: String
        let rear, belt, roof, backGlass, backRoof: Float
        var rearDoors = false
        var cargoWindow = false
        var tireRadius: Float = 0.33
        var wedge = false
        var cockpitOffset: Float = 0

        var windshield: Float { (wedge ? 1.46 : 1.15) + cockpitOffset }

        static let coupe = Body(
            asset: "Vehicles/Coupe", rear: -1.97, belt: 0.87, roof: 1.31, backGlass: -1.46, backRoof: -1.22)
        static let wagon = Body(
            asset: "Vehicles/Wagon", rear: -2.25, belt: 0.87, roof: 1.44, backGlass: -1.93, backRoof: -1.69,
            cargoWindow: true)
        static let suv = Body(
            asset: "Vehicles/SUV", rear: -2.38, belt: 1.06, roof: 1.79, backGlass: -2.22, backRoof: -1.81,
            rearDoors: true, tireRadius: 0.41)
        static let hatchback = Body(
            asset: "Vehicles/Hatchback", rear: -1.66, belt: 0.82, roof: 1.17, backGlass: -1.64, backRoof: -1.54,
            rearDoors: true)
        static let liftback = Body(
            asset: "Vehicles/Liftback", rear: -2.30, belt: 0.83, roof: 1.34, backGlass: -2.17, backRoof: -0.88,
            rearDoors: true)
        static let sportsCar = Body(
            asset: "Vehicles/SportsCar", rear: -2.19, belt: 0.69, roof: 1.04, backGlass: -0.94, backRoof: -0.54,
            tireRadius: 0.31, wedge: true, cockpitOffset: -0.55)
    }
    private static let appearances: [(body: Body, paint: V3)] = {
        func variants(cars: [V3], suvs: [V3]) -> [(Body, V3)] {
            [Body.coupe, .wagon].flatMap { body in cars.map { (body, $0) } }
                + suvs.map { (Body.suv, $0) }
                + [Body.hatchback, .liftback].flatMap { body in cars.map { (body, $0) } }
        }
        return variants(
            cars: [rgb(238, 90, 109), rgb(76, 211, 203), rgb(245, 189, 96), rgb(137, 170, 234)],
            suvs: [rgb(92, 151, 135), rgb(215, 209, 196)]
        )
            + variants(
                cars: [rgb(200, 115, 72), rgb(240, 231, 202), rgb(173, 121, 202), rgb(55, 111, 147)],
                suvs: [rgb(115, 102, 128), rgb(206, 173, 125)])
            + [(.sportsCar, rgb(234, 58, 50)), (.sportsCar, rgb(232, 229, 224))]
    }()

    static var vehicleLengths: [Float] { appearances.map { nose - ($0.body.rear - 0.03) } }

    static var vehicleAssetNames: Set<String> { Set(appearances.map(\.body.asset)) }

    static func vehicleDimensions(for name: String) -> OceanDriveTriangleAsset.Vehicle? {
        guard let body = appearances.first(where: { $0.body.asset == name })?.body else { return nil }
        return OceanDriveTriangleAsset.Vehicle(front: nose, rear: body.rear - 0.03, wheelbase: wheelbase)
    }

    private static let carAssets: [String: OceanDriveTriangleAsset] = {
        var assets: [String: OceanDriveTriangleAsset] = [:]
        for name in vehicleAssetNames.sorted() { assets[name] = bundledAsset(name) }
        return assets
    }()

    mutating func buildCarMeshes() -> [CarMesh] {
        var bodies: [String: CarMesh] = [:]
        return Self.appearances.map { body, paint in
            if bodies[body.asset] == nil {
                let vertex = mesh.vertices.count, triangle = mesh.triangles.count
                carMesh(body: body)
                let range = vertex..<mesh.vertices.count
                let radius = sqrt(mesh.vertices[range].reduce(Float.zero) { max($0, simd_length_squared($1.position)) })
                bodies[body.asset] = CarMesh(
                    vertices: range, triangles: triangle..<mesh.triangles.count, radius: radius)
            }
            var appearance = bodies[body.asset]!
            appearance.paint = paint
            return appearance
        }
    }

    // Local +X is the nose. Taper the glasshouse independently of the beltline.
    private mutating func carMesh(body: Body) {
        if let asset = Self.carAssets[body.asset] {
            appendCarMesh(asset)
            return
        }
        if body.wedge {
            wedgeBody(body)
        } else {
            passengerBody(body)
        }
        passengerCab(body)
        wheels(tireRadius: body.tireRadius)
    }

    private mutating func passengerBody(_ body: Body) {
        let rear = body.rear
        box(V3(rear, 0.31, -0.88), V3(2.08, body.belt, 0.88), nil)
        // Recessed grille and pale rear plate sit between the lamps.
        quad(
            V3(2.09, 0.50, 0.34), V3(2.09, 0.50, -0.34), V3(2.09, 0.70, -0.34), V3(2.09, 0.70, 0.34),
            rgb(53, 61, 72), .stucco)
        let plateX = rear - 0.01
        quad(
            V3(plateX, 0.52, -0.23), V3(plateX, 0.52, 0.23), V3(plateX, 0.68, 0.23), V3(plateX, 0.68, -0.23),
            rgb(221, 213, 184), .stucco)
        for side: Float in [-1, 1] {
            let lampZ = side * 0.59
            box(
                V3(2.06, 0.51, lampZ - 0.22), V3(2.11, 0.81, lampZ + 0.22), rgb(255, 234, 175), .neon,
                lamp: side > 0 ? .frontPositiveZ : .frontNegativeZ)
            box(
                V3(rear - 0.03, 0.54, lampZ - 0.23), V3(rear + 0.02, 0.80, lampZ + 0.23), rgb(255, 44, 65), .tailLamp,
                lamp: side > 0 ? .rearPositiveZ : .rearNegativeZ)
        }
    }

    private mutating func wedgeBody(_ body: Body) {
        let shoulder = V3(body.windshield, body.belt, 0.88), tip = V3(2.08, 0.43, 0.76)
        let opposite = V3(1, 1, -1)
        box(V3(body.rear, 0.23, -shoulder.z), shoulder, nil)
        quad(shoulder, tip, tip * opposite, shoulder * opposite, nil, .stucco)
        let chin = V3(tip.x, 0.23, tip.z)
        quad(chin, chin * opposite, tip * opposite, tip, nil, .stucco)
        let sill = V3(shoulder.x, chin.y, shoulder.z)
        quad(sill, chin, tip, shoulder, nil, .stucco)
        quad(chin * opposite, sill * opposite, shoulder * opposite, tip * opposite, nil, .stucco)

        let deckLength = body.backGlass + body.cockpitOffset - body.rear
        for fraction: Float in [0.20, 0.59] {
            let x = body.rear + deckLength * fraction
            let y = body.belt + 0.006
            quad(
                V3(x, y, 0.67), V3(x + 0.19, y, 0.67), V3(x + 0.19, y, -0.67), V3(x, y, -0.67),
                rgb(48, 52, 64), .stucco)
        }
        for side: Float in [-1, 1] {
            let lampZ = side * 0.49
            box(
                V3(2.06, 0.31, lampZ - 0.22), V3(Self.nose, 0.41, lampZ + 0.22), rgb(255, 234, 175), .neon,
                lamp: side > 0 ? .frontPositiveZ : .frontNegativeZ)
            box(
                V3(body.rear - 0.03, 0.49, lampZ - 0.35), V3(body.rear + 0.01, 0.63, lampZ + 0.35),
                rgb(255, 44, 65), .tailLamp, lamp: side > 0 ? .rearPositiveZ : .rearNegativeZ)
        }
    }

    private mutating func passengerCab(_ body: Body) {
        let offset = V3(body.cockpitOffset, 0, 0)
        let back = body.backGlass + offset.x, windshield = body.windshield
        let foot = [
            V3(back, body.belt, 0.84), V3(windshield, body.belt, 0.84),
            V3(windshield, body.belt, -0.84), V3(back, body.belt, -0.84),
        ]
        let top = [
            V3(body.backRoof, body.roof, 0.69), V3(0.48, body.roof, 0.69),
            V3(0.48, body.roof, -0.69), V3(body.backRoof, body.roof, -0.69),
        ].map { $0 + offset }
        for side in foot.indices {
            let next = (side + 1) % 4
            // Paint both faces of each corner pillar so it reads from the front, side and rear.
            let sillStart = lerp(foot[side], foot[next], 0.08), sillEnd = lerp(foot[next], foot[side], 0.08)
            let roofStart = lerp(top[side], top[next], 0.08), roofEnd = lerp(top[next], top[side], 0.08)
            quad(foot[side], sillStart, roofStart, top[side], nil, .stucco)
            quad(sillStart, sillEnd, roofEnd, roofStart, rgb(84, 135, 165), .glass)
            quad(sillEnd, foot[next], top[next], roofEnd, nil, .stucco)
        }
        box(top[3], top[1] + V3(0, 0.09, 0), nil)
        for side: Float in [-1, 1] {
            let mirrorZ = side * 0.91
            box(
                V3(0.76, body.belt, mirrorZ - 0.105) + offset, V3(1.00, body.belt + 0.13, mirrorZ + 0.105) + offset,
                nil)
            let sill = V3(-0.43, body.belt, side * 0.85) + offset
            let rail = V3(-0.36, body.roof, side * 0.70) + offset
            let pillar = V3(side * 0.12, 0, 0)
            quad(sill, sill + pillar, rail + pillar, rail, nil, .stucco)
            if body.cargoWindow {
                let lower = V3(-1.29, body.belt, side * 0.85), upper = V3(-1.21, body.roof, side * 0.70)
                let halfWidth = V3(side * 0.08, 0, 0)
                quad(lower - halfWidth, lower + halfWidth, upper + halfWidth, upper - halfWidth, nil, .stucco)
            }
            if body.rearDoors {
                // One handle per side door, below the leading and trailing passenger windows.
                for x: Float in [-1.01, -0.21] {
                    let z = side * 0.885
                    let handle = V3(side * 0.20, 0, 0)
                    let p = V3(x, body.belt - 0.12, z) + offset
                    let rise = V3(0, 0.05, 0)
                    quad(p, p + handle, p + handle + rise, p + rise, nil, .stucco, role: "doorHandle")
                }
            }
        }
    }

    private mutating func wheels(tireRadius: Float) {
        for side: Float in [-1, 1] {
            for axle: Float in [-1.30, 1.36] {
                // Three horizontal chords fill the octagonal tire flush with the side panel.
                let center = V3(axle, tireRadius + 0.02, side * 0.90)
                let tire = rgb(44, 42, 61)
                let chord = tireRadius * (0.15 / 0.33)
                let heights = [-tireRadius, -chord, chord, tireRadius]
                let widths = [chord, tireRadius, tireRadius, chord]
                for band in 0..<3 {
                    let a = V3(side * widths[band], heights[band], 0),
                        b = V3(side * widths[band + 1], heights[band + 1], 0)
                    quad(center + V3(-a.x, a.y, 0), center + a, center + b, center + V3(-b.x, b.y, 0), tire, .stucco)
                }
                let inset = V3(0, 0, -side * 0.20)
                let rim =
                    heights.indices.map { center + V3(side * widths[$0], heights[$0], 0) }
                    + heights.indices.reversed().map { center + V3(-side * widths[$0], heights[$0], 0) }
                for i in rim.indices {
                    let j = (i + 1) % rim.count
                    quad(rim[i], rim[i] + inset, rim[j] + inset, rim[j], tire, .stucco)
                }
                box(center + V3(-0.13, -0.13, -0.012), center + V3(0.13, 0.13, 0.012), rgb(174, 178, 189))
            }
        }
    }
}
