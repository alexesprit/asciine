import Foundation
import Metal

let retry = "Run verification from a macOS session whose process can access a Metal GPU."
guard let device = MTLCreateSystemDefaultDevice() else {
    FileHandle.standardError.write(Data("Metal preflight: no default device is available. \(retry)\n".utf8))
    exit(1)
}
guard device.makeCommandQueue() != nil else {
    FileHandle.standardError.write(
        Data("Metal preflight: \(device.name) could not create a command queue. \(retry)\n".utf8))
    exit(1)
}
print("Metal preflight: \(device.name) is available and can create a command queue.")
