import Foundation
import Metal

final class ShaderLibrary {
    static func load(_ name: String, device: MTLDevice) throws -> MTLLibrary {
        try device.makeLibrary(URL: url(name))
    }

    /// Resolves the same resource for loading and offscreen build-provenance inspection.
    static func url(_ name: String) throws -> URL {
        let owner = Bundle(for: ShaderLibrary.self)
        // The saver owns its resources even when a different app hosts it.
        // Standalone tools ship the same Shaders directory beside the executable.
        let directory =
            owner.bundleURL.pathExtension == "saver"
            ? owner.resourceURL : owner.executableURL?.deletingLastPathComponent()
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        return directory.appendingPathComponent("Shaders").appendingPathComponent(name + ".metallib")
    }
}

extension MTLLibrary {
    /// Builds a compute pipeline, supplying the shared HDR/EDR cell-packing
    /// function constant (false = historical RGBA8 clamp). Kernels that do not
    /// read packRGB ignore the value; the supplied constant makes every Grid.h
    /// consumer's requirements satisfied.
    func computePipeline(_ name: String) throws -> MTLComputePipelineState {
        try computePipeline(name, extendedRange: false)
    }

    func computePipeline(_ name: String, extendedRange: Bool) throws -> MTLComputePipelineState {
        let constants = MTLFunctionConstantValues()
        var value = extendedRange
        constants.setConstantValue(&value, type: .bool, index: gridHDRCellsFunctionConstant)
        let function = try makeFunction(name: name, constantValues: constants)
        return try device.makeComputePipelineState(function: function)
    }
}

/// Index shared with Grid.h's GRID_HDR_CELLS_FUNCTION_CONSTANT.
let gridHDRCellsFunctionConstant = 20
