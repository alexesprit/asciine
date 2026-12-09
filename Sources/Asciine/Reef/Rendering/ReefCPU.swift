import Foundation
import QuartzCore
import simd

final class ReefCPU: CPURasterAdapter {
    let scene: ReefScene
    var buf: CellBuffer { output.buf }
    var world: ReefWorld { scene.world }
    var cam: Camera { scene.cam }

    private var charCount = 0

    let output: CPUGrid
    init(scene: ReefScene) {
        self.scene = scene
        output = CPUGrid(cols: scene.cols, rows: scene.rows, depth: .reciprocal, range: ReefScene.rasterRange)
    }

    @discardableResult
    func render(measure: Bool = false, profile: CPUFrameProfile? = nil) -> (geometry: Double, resolve: Double) {
        buf.submissionProfile = profile
        buf.measureSubmission { buf.clear() }
        let rasterBeforeDraw = profile?.softwareRaster ?? 0
        let geometryStart = measure ? CACurrentMediaTime() : 0
        let geometryCPUStart = profile != nil ? threadCPUTime() : 0
        drawGeometry(
            to: CameraRaster(buffer: buf, camera: cam))
        let geometryCPUEnd = profile != nil ? threadCPUTime() : 0
        let resolveStart = measure ? CACurrentMediaTime() : 0
        buf.submissionProfile = nil
        if let profile {
            profile.geometry += geometryCPUEnd - geometryCPUStart - (profile.softwareRaster - rasterBeforeDraw)
        }
        let resolveCPUStart = profile != nil ? threadCPUTime() : 0
        charCount = resolve()
        let resolveEnd = measure ? CACurrentMediaTime() : 0
        if let profile { profile.resolve += threadCPUTime() - resolveCPUStart }
        return (resolveStart - geometryStart, resolveEnd - resolveStart)
    }

    var hudCounter: HUDCounter<UInt32>? { (ReefScene.countLabel, UInt32(charCount)) }

    private func drawGeometry(to buf: CameraRaster) {
        world.anemone.draw(buf, cam, light: scene.environment.sideDirection, rockTint: world.palette.crevice)
        world.fish.draw(buf, cam, time: world.time, light: scene.environment.direction)
        drawCorals(buf)
        drawParticles(buf)
        ReefClamShape.draw(world.clam) { a, b, color in
            let start = buf.project(a), end = buf.project(b)
            buf.measureSubmission { buf.line(start, end, color) }
        }
    }

    /// Where a point of a sea fan is now. It sways with the water and, like
    /// the arms of the anemone, goes along with the water the fish drags
    /// past. The higher up the fan, the more it gives; the foot stays put.
    @inline(__always) private func swayed(_ p: V3, _ ph: Float) -> V3 {
        let near = exp(-simd_length_squared(p - world.fish.pos) / 0.2)
        return p + V3(0.05 * p.y * sin(world.time * 0.6 + ph + p.y * 2), 0, 0) + world.fish.vel * (near * 0.5 * p.y)
    }

    private func drawCorals(_ buf: CameraRaster) {
        for c in world.corals {
            for s in c.segs {
                let a = buf.project(swayed(s.a, c.ph))
                let end = swayed(s.b, c.ph)
                let b = buf.project(end)
                let lit = (0.35 + 0.9 * s.b.y) * fog(b.z)
                let color = c.tint * min(lit, 0.85)
                buf.measureSubmission { buf.line(a, b, color) }
            }
            for (i, t) in c.tips.enumerated() {
                let tip = swayed(t, c.ph) + V3(0, 0.02, 0)
                let p = buf.project(tip)
                let lit = min((0.5 + 0.9 * t.y) * fog(p.z), 1)
                let glyph = i % 3 == 0 ? ch("o") : ch("*")
                let color = c.tint * lit
                buf.measureSubmission { buf.mark(p, glyph, color, bias: -0.01) }
            }
        }
    }

    private func drawParticles(_ buf: CameraRaster) {
        let blue = rgb(104, 160, 250)
        for s in world.snow {
            let p = buf.project(s.p)
            let z = p.z
            if z < 0.6 { continue }
            let w = 0.5 + 0.5 * sin(world.time * s.sp + s.ph)
            let b = 0.3 + 0.7 * w * w
            let g: UInt8 = b < 0.5 ? ch(".") : (b < 0.8 ? ch("+") : ch("*"))
            let color = blue * (b * (0.45 + 0.55 * fog(z)))
            buf.measureSubmission { buf.mark(p, g, color, bias: 0) }
        }
        let pale = rgb(170, 214, 255)
        for b in world.bubbles where b.delay <= 0 {
            let p = buf.project(b.p)
            let z = p.z
            if z < 0.6 { continue }
            let g: UInt8 = b.size < 0.4 ? ch(".") : (b.size < 0.75 ? ch("o") : ch("O"))
            let color = pale * (0.85 * fog(z))
            buf.measureSubmission { buf.mark(p, g, color, bias: 0) }
        }
    }

}
