import Foundation
import QuartzCore
import simd

final class CPUReefRenderer: SceneCPU {
    let scene: ReefScene
    private var buf: CellBuffer { output.buf }
    private var world: ReefWorld { scene.world }
    private var cam: Camera { scene.cam }
    private var rows: Int { buf.rows }
    private var cols: Int { buf.cols }

    private var charCount = 0

    let output: CPUGrid
    init(scene: ReefScene) {
        self.scene = scene
        output = CPUGrid(cols: scene.cols, rows: scene.rows)
    }

    @discardableResult
    func render(measure: Bool = false, profile: CPUFrameProfile? = nil) -> (geometry: Double, resolve: Double) {
        scene.updateCamera()
        buf.submissionProfile = profile
        buf.measureSubmission { buf.clear() }
        let rasterBeforeDraw = profile?.softwareRaster ?? 0
        let geometryStart = measure ? CACurrentMediaTime() : 0
        let geometryCPUStart = profile != nil ? threadCPUTime() : 0
        drawGeometry(to: buf)
        let geometryCPUEnd = profile != nil ? threadCPUTime() : 0
        let resolveStart = measure ? CACurrentMediaTime() : 0
        buf.submissionProfile = nil
        if let profile {
            profile.geometry += geometryCPUEnd - geometryCPUStart - (profile.softwareRaster - rasterBeforeDraw)
        }
        let resolveCPUStart = profile != nil ? threadCPUTime() : 0
        resolve()
        let resolveEnd = measure ? CACurrentMediaTime() : 0
        if let profile { profile.resolve += threadCPUTime() - resolveCPUStart }
        return (resolveStart - geometryStart, resolveEnd - resolveStart)
    }

    var hudCounter: HUDCounter<UInt32>? { (ReefScene.countLabel, UInt32(charCount)) }

    private func drawGeometry<G: ReefGeometry>(to buf: G) {
        world.anemone.draw(buf, cam)
        world.fish.draw(buf, cam, time: world.time)
        drawCorals(buf)
        drawParticles(buf)
    }

    /// Where a point of a sea fan is now. It sways with the water and, like
    /// the arms of the anemone, goes along with the water the fish drags
    /// past. The higher up the fan, the more it gives; the foot stays put.
    @inline(__always) private func swayed(_ p: V3, _ ph: Float) -> V3 {
        let near = exp(-simd_length_squared(p - world.fish.pos) / 0.2)
        return p + V3(0.05 * p.y * sin(world.time * 0.6 + ph + p.y * 2), 0, 0) + world.fish.vel * (near * 0.5 * p.y)
    }

    private func drawCorals<G: ReefGeometry>(_ buf: G) {
        for c in world.corals {
            for s in c.segs {
                let a = buf.position(swayed(s.a, c.ph), cam)
                let end = swayed(s.b, c.ph)
                let b = buf.position(end, cam)
                let lit = (0.35 + 0.9 * s.b.y) * fog(buf.eyeDepth(end, b, cam))
                let color = c.tint * min(lit, 0.85)
                buf.measureSubmission { buf.line(a, b, color) }
            }
            for (i, t) in c.tips.enumerated() {
                let tip = swayed(t, c.ph) + V3(0, 0.02, 0)
                let p = buf.position(tip, cam)
                let lit = min((0.5 + 0.9 * t.y) * fog(buf.eyeDepth(tip, p, cam)), 1)
                let glyph = i % 3 == 0 ? ch("o") : ch("*")
                let color = c.tint * lit
                buf.measureSubmission { buf.mark(p, glyph, color, bias: -0.01) }
            }
        }
    }

    private func drawParticles<G: ReefGeometry>(_ buf: G) {
        let blue = rgb(104, 160, 250)
        for s in world.snow {
            let p = buf.position(s.p, cam)
            let z = buf.eyeDepth(s.p, p, cam)
            if z < 0.6 { continue }
            let w = 0.5 + 0.5 * sin(world.time * s.sp + s.ph)
            let b = 0.3 + 0.7 * w * w
            let g: UInt8 = b < 0.5 ? ch(".") : (b < 0.8 ? ch("+") : ch("*"))
            let color = blue * (b * (0.45 + 0.55 * fog(z)))
            buf.measureSubmission { buf.mark(p, g, color, bias: 0) }
        }
        let pale = rgb(170, 214, 255)
        for b in world.bubbles where b.delay <= 0 {
            let p = buf.position(b.p, cam)
            let z = buf.eyeDepth(b.p, p, cam)
            if z < 0.6 { continue }
            let g: UInt8 = b.size < 0.4 ? ch(".") : (b.size < 0.75 ? ch("o") : ch("O"))
            let color = pale * (0.85 * fog(z))
            buf.measureSubmission { buf.mark(p, g, color, bias: 0) }
        }
    }

    /// What shows through where nothing was drawn: shafts of light and the
    /// dotted sand.
    @inline(__always) private func background(_ c: Int, _ r: Int) -> (UInt8, V3) {
        let dr = Float(r) + 0.5 - cam.cy
        if dr > 0.6 && c & 1 == 0 {
            let zd = cam.focal * cam.pos.y / dr
            if zd < 24 {
                let wx = cam.pos.x + (Float(c) + 0.5 - cam.cx) / (cam.focal * cam.aspect) * zd
                let wz = cam.pos.z - zd
                var b = 0.2 + 0.8 * vnoise(wx * 1.25 + world.time * 0.07, wz * 1.25 - world.time * 0.05)
                b *= smooth(24, 8, zd)
                // it is dark under the anemone
                let ex = wx / (world.anemone.rx * 1.25), ez = wz / 1.0
                b *= 0.15 + 0.85 * smooth(0.45, 1.25, (ex * ex + ez * ez).squareRoot())
                if b > 0.1 {
                    let g: UInt8 = b > 0.52 ? ch(":") : ch(".")
                    return (g, world.palette.sand * (0.3 + 0.55 * b))
                }
            }
        }

        // light falls in slanted lanes; the dashes on a lane creep downwards
        let lane = c + r
        if lane % 3 == 0 {
            let band = vnoise(Float(lane) * 0.042 + world.time * 0.025, 3.7)
            var inten = max(0, band - 0.56) / 0.44
            inten *= smooth(cam.cy + 8, cam.cy - 14, Float(r))
            if inten > 0.04 {
                let shift = Int(world.time * 1.3)
                if hash01(lane, (r - shift) >> 2) < 0.5 {
                    return (ch("/"), world.palette.light * (0.22 + 0.7 * inten))
                }
            }
        }
        return (0, .zero)
    }

    private func resolve() {
        var n = 0
        let armN = Float(Anemone.ramp.count)
        let bodyN = Float(Fish.ramp.count)
        for r in 0..<rows {
            for c in 0..<cols {
                let i = r * cols + c
                switch buf.mat[i] {
                case Mat.empty:
                    let (g, col) = background(c, r)
                    buf.glyph[i] = g
                    buf.color[i] = col

                case Mat.direct:
                    n += 1

                case Mat.body:
                    n += 1
                    let l = buf.lum[i]
                    let (base, mark) = Fish.skin(buf.par[i])
                    if mark == 3 {
                        // the dark edge of a bar
                        buf.glyph[i] = ch("|")
                        buf.color[i] = base * (0.45 + 0.5 * l)
                        continue
                    }
                    if mark == 4 {
                        buf.glyph[i] = ch("_")
                        buf.color[i] = base * (0.5 + 0.5 * l)
                        continue
                    }
                    if mark == 2 {
                        buf.glyph[i] = ch("@")
                        buf.color[i] = base
                        continue
                    }
                    if mark == 1 {
                        buf.glyph[i] = ch("0")
                        buf.color[i] = base * min(1, 0.6 + 0.6 * l)
                        continue
                    }
                    let e = buf.rim(c, r)
                    if e.edge && l < 0.5 {
                        buf.glyph[i] = rimGlyph(e.gx, e.gy, round: true)
                        buf.color[i] = base * (0.3 + 0.6 * l)
                    } else {
                        let k = min(Int(pow(l, 0.85) * bodyN), Fish.ramp.count - 1)
                        buf.glyph[i] = Fish.ramp[k]
                        buf.color[i] = base * (0.36 + 0.7 * l)
                    }

                case Mat.arm:
                    let l = buf.lum[i]
                    let e = buf.rim(c, r)
                    if e.edge {
                        n += 1
                        let p = buf.par[i]
                        let g: UInt8
                        if abs(e.gx) + abs(e.gy) < 0.5 {
                            g = strokeGlyph(p.y, p.z)
                        } else {
                            g = rimGlyph(e.gx, e.gy, round: false)
                        }
                        let lb = max(l, 0.17)
                        buf.glyph[i] = g
                        buf.color[i] =
                            lerp(world.palette.anemone, world.palette.anemoneTip, smooth(0.15, 0.7, lb))
                            * (0.3 + 0.7 * lb)
                    } else if l < 0.09 {
                        buf.glyph[i] = 0
                        buf.color[i] = .zero
                    } else {
                        n += 1
                        let k = min(Int(pow(l, 0.8) * armN), Anemone.ramp.count - 1)
                        buf.glyph[i] = Anemone.ramp[k]
                        buf.color[i] =
                            lerp(world.palette.anemone, world.palette.anemoneTip, smooth(0.1, 0.65, l))
                            * (0.3 + 0.72 * l)
                    }

                default:
                    break
                }
            }
        }
        charCount = n
    }

}
