import Foundation
import Metal

final class ShaderLibrary {
    static func load(_ name: String, device: MTLDevice) throws -> MTLLibrary {
        let owner = Bundle(for: ShaderLibrary.self)
        // The saver owns its resources even when a different app hosts it.
        // Standalone tools ship the same Shaders directory beside the executable.
        let directory =
            owner.bundleURL.pathExtension == "saver"
            ? owner.resourceURL : owner.executableURL?.deletingLastPathComponent()
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let url = directory.appendingPathComponent("Shaders").appendingPathComponent(name + ".metallib")
        return try device.makeLibrary(URL: url)
    }
}

extension MTLLibrary {
    func computePipeline(_ name: String) throws -> MTLComputePipelineState {
        guard let function = makeFunction(name: name) else { throw MissingShaderFunction(name: name) }
        return try device.makeComputePipelineState(function: function)
    }
}

private struct MissingShaderFunction: LocalizedError {
    let name: String
    var errorDescription: String? { "Missing Metal function " + name }
}
