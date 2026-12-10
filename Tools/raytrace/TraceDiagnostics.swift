import AsciineRenderToolSupport
import Metal
import QuartzCore

@testable import AsciineEngine

func measureRefit(_ experiment: RaytraceExperiment, device: MTLDevice) throws {
    guard let tracer = experiment.raytracer else { return }
    guard let queue = device.makeCommandQueue()
    else { throw offscreenFailure("Could not create a refit measurement queue.") }
    var encodingWall = 0.0, gpu = 0.0
    var observations = 0, gpuObservations = 0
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
                encodingWall += end - start
                observations += 1
                let start = command.gpuStartTime, end = command.gpuEndTime
                if start.isFinite, end.isFinite, start > 0, end > start {
                    gpu += end - start
                    gpuObservations += 1
                }
            }
        }
    }
    guard observations > 0 else {
        print("isolated_refit unavailable n=0")
        return
    }
    let gpuMean =
        gpuObservations > 0
        ? String(format: "%.5f", 1000 * gpu / Double(gpuObservations)) : "unavailable"
    print(
        String(
            format: "isolated_refit encoding_wall_ms=%.5f n=%d gpu_ms=%@ gpu_n=%d/%d",
            1000 * encodingWall / Double(observations), observations, gpuMean, gpuObservations, observations))
}
