import simd

extension ReefCPU {
    /// Shafts of light and dotted sand show through uncovered cells.
    @inline(__always) private func background(_ c: Int, _ r: Int, camera: Camera) -> (UInt8, V3) {
        let dr = Float(r) + 0.5 - camera.cy
        let ray =
            camera.fwd + camera.right * ((Float(c) + 0.5 - camera.cx) / (camera.focal * camera.aspect))
            - camera.up * (dr / camera.focal)
        let distance = -camera.pos.y / ray.y
        if ray.y < -0.000001 && distance >= Camera.nearDistance && c & 1 == 0 {
            let zd = distance
            if zd < 24 {
                let wx = camera.pos.x + ray.x * zd
                let wz = camera.pos.z + ray.z * zd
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
            inten *= smooth(camera.cy + 8, camera.cy - 14, Float(r))
            if inten > 0.04 {
                let shift = Int(world.time * 1.3)
                if hash01(lane, (r - shift) >> 2) < 0.5 {
                    return (ch("/"), world.palette.light * (0.22 + 0.7 * inten))
                }
            }
        }
        return (0, .zero)
    }

    func resolve() -> Int {
        let rows = buf.rows, cols = buf.cols
        let camera = cam
        var n = 0
        let armN = Float(Anemone.ramp.count)
        let bodyN = Float(Fish.ramp.count)
        for r in 0..<rows {
            for c in 0..<cols {
                let i = r * cols + c
                switch buf.mat[i] {
                case Mat.empty:
                    let (g, col) = background(c, r, camera: camera)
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
                        let k = min(Int(pow(clamp01(l), 0.85) * bodyN), Fish.ramp.count - 1)
                        buf.glyph[i] = Fish.ramp[k]
                        buf.color[i] = base * (0.36 + 0.7 * l)
                    }

                case Mat.crevice:
                    n += 1
                    let light = buf.lum[i]
                    let k = min(Int(clamp01(light) * armN), Anemone.ramp.count - 1)
                    buf.glyph[i] = Anemone.ramp[k]
                    buf.color[i] = buf.par[i] * (0.18 + 0.43 * light)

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
                        let k = min(Int(pow(clamp01(l), 0.8) * armN), Anemone.ramp.count - 1)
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
        let gain = scene.environment.rasterGain
        for i in buf.color.indices { buf.color[i] *= gain }
        return n
    }

}

private extension CellBuffer {
    /// Is this cell on the visible rim of its object, and which way does the
    /// rim run? The gradient points into the object.
    /// Metal counterpart: Neighborhood.rim in ReefResolve.metal.
    @inline(__always) func rim(_ c: Int, _ r: Int) -> (edge: Bool, gx: Float, gy: Float) {
        let i = r * cols + c
        let id = oid[i]
        let closer = linearDepth(at: i) - 0.02
        let cutoff = closer > 0 ? depthEncoding.encode(closer) : -.infinity

        @inline(__always) func inside(_ dc: Int, _ dr: Int) -> Float {
            let cc = c + dc, rr = r + dr
            if cc < 0 || rr < 0 || cc >= cols || rr >= rows { return 1 }
            let j = rr * cols + cc
            if oid[j] == id && mat[j] == mat[i] { return 1 }
            // something nearer covers that cell: the rim there is not ours
            if mat[j] != Mat.empty && depth[j] < cutoff { return 1 }
            return 0
        }

        let l = inside(-1, 0), rt = inside(1, 0), u = inside(0, -1), d = inside(0, 1)
        var edge = l == 0 || rt == 0
        if !edge {
            // a flat rim only gets an outline if the shape is thick enough
            // to still have a filling under it
            if u == 0 && d == 0 { return (false, 0, 0) }
            if u == 0 { edge = inside(0, 2) == 1 && inside(0, 3) == 1 }
            if d == 0 { edge = inside(0, -2) == 1 && inside(0, -3) == 1 }
        }
        if !edge { return (false, 0, 0) }
        let ul = inside(-1, -1), ur = inside(1, -1), dl = inside(-1, 1), dr = inside(1, 1)
        let gx = (ur + 2 * rt + dr) - (ul + 2 * l + dl)
        let gy = (dl + 2 * d + dr) - (ul + 2 * u + ur)
        return (true, gx, gy)
    }
}

/// Character for a rim cell given the inward gradient.
@inline(__always) private func rimGlyph(_ gx: Float, _ gy: Float, round: Bool) -> UInt8 {
    let tx = -gy, ty = gx
    let ax = abs(tx), ay = abs(ty)
    if ay < 0.42 * ax { return gy > 0 ? ch("-") : ch("_") }
    if ax < 0.42 * ay { return round ? (gx > 0 ? ch("(") : ch(")")) : ch("|") }
    return tx * ty < 0 ? ch("/") : ch("\\")
}
