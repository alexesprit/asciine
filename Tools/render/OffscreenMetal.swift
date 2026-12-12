import AsciineRenderToolSupport
import Metal

private let metalAccessHint =
    "Run make check-metal-access in this session, or rerun from a macOS session with access to a Metal GPU."

let offscreenRendererUnavailable =
    "Could not initialize the ASCII renderer. Check the staged shaders and Metal command queue access. \(metalAccessHint)"

func requireOffscreenMetalDevice() throws -> MTLDevice {
    guard let device = MTLCreateSystemDefaultDevice() else {
        throw offscreenFailure("No default Metal device is available. \(metalAccessHint)")
    }
    return device
}

func requireOffscreenMetalQueue(_ device: MTLDevice) throws -> MTLCommandQueue {
    guard let queue = device.makeCommandQueue() else {
        throw offscreenFailure("Could not create a Metal command queue on \(device.name). \(metalAccessHint)")
    }
    return queue
}
