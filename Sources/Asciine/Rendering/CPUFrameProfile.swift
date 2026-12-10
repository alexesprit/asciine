import Foundation

@inline(__always) func threadCPUTime() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
}

final class CPUFrameProfile {
    var geometry = 0.0
    var preparation = 0.0
    var softwareRaster = 0.0
    var resolve = 0.0
    var glow = 0.0
    var previousWait = 0.0
    var previousWaitCPU = 0.0
}
