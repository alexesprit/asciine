import Foundation
import Testing

@testable import AsciineEngine

struct OceanDriveAssetTests {
    private static let valid = """
        {
          "version": 1,
          "kind": "street",
          "vertices": [
            {"position": [0, 0, 0], "normal": [0, 0, 1]},
            {"position": [1, 0, 0], "normal": [0, 0, 1]},
            {"position": [0, 1, 0], "normal": [0, 0, 1]}
          ],
          "triangles": [{"indices": [0, 1, 2], "material": 0}],
          "materials": [{"finish": 3, "pigment": [1, 0.5, 0.25]}],
          "surfaces": []
        }
        """

    private func load(_ text: String) throws -> OceanDriveTriangleAsset {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("fixture.json")
        try Data(text.utf8).write(to: url)
        return try OceanDriveTriangleAsset(url: url)
    }

    @Test func standaloneTriangleLoadsWithNoLogicalSurface() throws {
        let asset = try load(Self.valid)
        #expect(asset.mesh.vertices.count == 3 && asset.mesh.triangles.count == 1)
        #expect(asset.mesh.triangles[0].indices == SIMD3(0, 1, 2))
        #expect(asset.mesh.triangles[0].surface == nil)
        #expect(asset.mesh.triangles[0].material.finish == .stucco)
    }

    @Test(arguments: [
        ("1,", "2,", "unsupported mesh schema version"),
        ("[0, 1, 2]", "[0, 1, 4]", "nonexistent vertex"),
        ("[0, 1, 2]", "[0, 1, 0]", "degenerate"),
        ("[0, 0, 1]", "[0, 0, 0]", "invalid position or normal"),
        ("\"material\": 0", "\"material\": -1", "nonexistent vertex, material"),
        ("\"material\": 0", "\"material\": 0, \"lamp\": 1", "incompatible lamp group"),
        ("\"finish\": 3", "\"finish\": 10", "incompatible with street"),
        ("\"surfaces\": []", "\"unused\": []", "invalid mesh JSON"),
    ])
    func rejectsInvalidFiles(original: String, replacement: String, message: String) throws {
        let text = Self.valid.replacingOccurrences(of: original, with: replacement)
        do {
            _ = try load(text)
            Issue.record("Expected \(message)")
        } catch let error as OceanDriveTriangleAsset.Invalid {
            #expect(error.errorDescription?.contains("fixture.json:") == true)
            #expect(error.errorDescription?.contains(message) == true)
        }
    }
}
