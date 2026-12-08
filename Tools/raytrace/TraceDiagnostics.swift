import AsciineRenderToolSupport
import Metal
import QuartzCore

@testable import AsciineEngine

func measureRefit(_ experiment: RaytraceExperiment, device: MTLDevice) throws {
    guard let tracer = experiment.raytracer else { return }
    guard let queue = device.makeCommandQueue()
    else { throw offscreenFailure("Could not create a refit measurement queue.") }
    var cpu = 0.0, gpu = 0.0
    for index in 0..<390 {
        try autoreleasepool {
            experiment.scene.advance(1 / 60)
            guard let command = queue.makeCommandBuffer()
            else { throw offscreenFailure("Could not create refit command.") }
            let start = CACurrentMediaTime()
            guard try tracer.encodeAccelerationUpdate(command) else { return }
            let end = CACurrentMediaTime()
            command.commit()
            try waitForRaytrace(command)
            if index >= 90 {
                cpu += end - start
                gpu += command.gpuEndTime - command.gpuStartTime
            }
        }
    }
    print(String(format: "isolated_refit cpu_ms=%.5f gpu_ms=%.5f", cpu / 0.3, gpu / 0.3))
}
