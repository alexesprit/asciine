import AsciineShaderConstants
import Testing

@testable import AsciineEngine

struct ShaderConstantTests {

    @Test func shaderConstantsMatchSwift() {
        #expect(Camera.nearDistance == ASCIINE_NEAR_DISTANCE)
        #expect(OceanDriveScene.bloomThreshold == OCEAN_BLOOM_THRESHOLD)
        #expect(OceanDriveGeometry.Finish.glass.rawValue == OCEAN_GLASS)
        #expect(OceanDriveGeometry.Finish.window.rawValue == OCEAN_WINDOW)
        #expect(OceanDriveGeometry.Finish.neon.rawValue == OCEAN_NEON)
        #expect(OceanDriveGeometry.Finish.tailLamp.rawValue == OCEAN_TAIL_LAMP)
        #expect(OceanDriveGeometry.Finish.canopyLamp.rawValue == OCEAN_CANOPY_LAMP)
        #expect(gridHDRCellsFunctionConstant == Int(GRID_HDR_CELLS_FUNCTION_CONSTANT))
    }
}
