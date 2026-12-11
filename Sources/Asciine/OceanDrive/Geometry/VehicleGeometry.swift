import Foundation
import simd

extension OceanDriveGeometry {
    private struct Body {
        let asset: String
        let rear: Float

        static let coupe = Body(asset: "Vehicles/Coupe", rear: -1.97)
        static let wagon = Body(asset: "Vehicles/Wagon", rear: -2.25)
        static let suv = Body(asset: "Vehicles/SUV", rear: -2.38)
        static let hatchback = Body(asset: "Vehicles/Hatchback", rear: -1.66)
        static let liftback = Body(asset: "Vehicles/Liftback", rear: -2.30)
        static let sportsCar = Body(asset: "Vehicles/SportsCar", rear: -2.19)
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

    private static let carAssets = Result {
        try Dictionary(uniqueKeysWithValues: vehicleAssetNames.sorted().map { ($0, try checkedAsset($0)) })
    }

    mutating func buildCarMeshes() throws -> [CarMesh] {
        let assets = try Self.carAssets.get()
        var bodies: [String: CarMesh] = [:]
        return Self.appearances.map { body, paint in
            if bodies[body.asset] == nil {
                let vertex = mesh.vertices.count, triangle = mesh.triangles.count
                appendCarMesh(assets[body.asset]!)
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
}
