// Synthesizes a stereo ambient loop: slow pads over a low drone, the
// muffled rush of water, a few glassy notes, bubbles and something large
// calling far away. Everything is periodic over the loop, so the end runs
// into the beginning without a seam.
//
//   make build/music/ambient.wav

import Foundation

let SR = 44100.0
let LOOP = 192.0
let N = Int(SR * LOOP)
let TWO_PI = 2.0 * Double.pi

struct RNG {
    private var s: UInt64
    init(_ seed: UInt64) {
        s = (seed &+ 0x9E37_79B9_7F4A_7C15) | 1
        for _ in 0..<8 { _ = next() }
    }
    mutating func next() -> UInt64 {
        s ^= s >> 12
        s ^= s << 25
        s ^= s >> 27
        return s &* 2_685_821_657_736_338_717
    }
    mutating func uni() -> Double { Double(next() >> 11) / 9_007_199_254_740_992 }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * uni() }
    mutating func int(_ n: Int) -> Int { Int(next() >> 33) % max(n, 1) }
}

/// A stereo track as long as the loop. Writing past the end wraps around.
final class Bus {
    var l = [Float](repeating: 0, count: N)
    var r = [Float](repeating: 0, count: N)

    @inline(__always) func add(_ i: Int, _ x: Float, _ pan: Float) {
        // equal-power pan, -1 left … 1 right
        let a = (pan + 1) * 0.25 * Float.pi
        let j = i % N
        l[j] += x * cos(a)
        r[j] += x * sin(a)
    }

    func mix(into o: Bus, gain: Float) {
        for i in 0..<N {
            o.l[i] += l[i] * gain
            o.r[i] += r[i] * gain
        }
    }

    func rms() -> Double {
        var s = 0.0
        for i in 0..<N { s += Double(l[i] * l[i] + r[i] * r[i]) }
        return (s / Double(2 * N)).squareRoot()
    }
}

func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

/// Run a per-sample process twice round the loop and keep the second lap:
/// by then every filter and echo holds the tail of the loop's end.
func twice(_ body: (_ i: Int, _ keep: Bool) -> Void) {
    for i in 0..<N { body(i, false) }
    for i in 0..<N { body(i, true) }
}

var rng = RNG(20261203)

// MARK: pads

// D minor, eight slow chords of 24 s each
let chords: [[Double]] = [
    [38, 45, 53, 60, 64],  // Dm9
    [34, 41, 50, 57, 60],  // Bbmaj9
    [29, 41, 48, 57, 64],  // Fmaj7
    [33, 40, 52, 55, 60],  // Am7
    [38, 45, 52, 53, 60],  // Dm9, closer
    [31, 38, 46, 53, 57],  // Gm9
    [34, 41, 45, 50, 64],  // Bbmaj7#11
    [36, 43, 50, 52, 57],  // C6/9
]
let chordLen = LOOP / Double(chords.count)

let pads = Bus()

func padVoice(start: Double, midi: Double, gain: Double) {
    let attack = 9.0, hold = chordLen - 7.0, release = 13.0
    let total = attack + hold + release
    let count = Int(total * SR)
    let i0 = Int(start * SR)
    let f0 = hz(midi)
    // higher notes are purer
    let bright = max(0.0, min(1.0, (72 - midi) / 40))
    let harm: [Double] = [1, 0.40 * bright, 0.22 * bright, 0.10 * bright, 0.05 * bright]
    for osc in 0..<3 {
        let cents = (Double(osc) - 1) * 5.5 + rng.range(-1.5, 1.5)
        let f = f0 * pow(2, cents / 1200)
        let pan = Float((Double(osc) - 1) * 0.55 + rng.range(-0.2, 0.2))
        let ph0 = rng.range(0, TWO_PI)
        let lfoF = rng.range(0.05, 0.13), lfoP = rng.range(0, TWO_PI)
        let dph = TWO_PI * f / SR
        var ph = ph0
        for n in 0..<count {
            let t = Double(n) / SR
            var env: Double
            if t < attack {
                let x = sin(0.5 * Double.pi * t / attack)
                env = x * x
            } else if t < attack + hold {
                env = 1
            } else {
                let x = cos(0.5 * Double.pi * (t - attack - hold) / release)
                env = x * x
            }
            env *= 0.78 + 0.22 * sin(TWO_PI * lfoF * t + lfoP)
            var s = 0.0
            for (h, a) in harm.enumerated() where a > 0.001 {
                s += a * sin(ph * Double(h + 1))
            }
            pads.add(i0 + n, Float(s * env * gain / 3), pan)
            ph += dph
            if ph > TWO_PI { ph -= TWO_PI }
        }
    }
}

for (c, notes) in chords.enumerated() {
    let start = Double(c) * chordLen
    for (k, m) in notes.enumerated() {
        // the bass note is the loudest, the top the softest
        let g = k == 0 ? 0.26 : 0.42 - 0.03 * Double(k)
        padVoice(start: start + Double(k) * 0.9, midi: m, gain: g)
        // the bass again an octave up, so it survives small speakers
        if k == 0 { padVoice(start: start + 0.4, midi: m + 12, gain: 0.24) }
    }
}

// the water takes the top off everything; the cutoff breathes slowly
let padsLP = Bus()
do {
    var l1 = 0.0, l2 = 0.0, r1 = 0.0, r2 = 0.0
    twice { i, keep in
        let t = Double(i) / SR
        let cut = 1150 + 520 * sin(TWO_PI * t / 64) + 220 * sin(TWO_PI * t / 24 + 1)
        let k = 1 - exp(-TWO_PI * cut / SR)
        l1 += k * (Double(pads.l[i]) - l1)
        l2 += k * (l1 - l2)
        r1 += k * (Double(pads.r[i]) - r1)
        r2 += k * (r1 - r2)
        if keep {
            padsLP.l[i] = Float(l2)
            padsLP.r[i] = Float(r2)
        }
    }
}

// MARK: drone

let drone = Bus()
do {
    // whole numbers of cycles in the loop
    let f1 = (hz(38) * LOOP).rounded() / LOOP  // D2
    let f2 = (hz(50) * LOOP).rounded() / LOOP  // D3
    for i in 0..<N {
        let t = Double(i) / SR
        let swell = 0.7 + 0.3 * sin(TWO_PI * t / 48)
        let a = sin(TWO_PI * f1 * t) * 0.55
        let b = sin(TWO_PI * f2 * t + 0.7) * 0.3 * (0.6 + 0.4 * sin(TWO_PI * t / 32 + 2))
        let x = Float((a + b) * swell)
        drone.l[i] = x
        drone.r[i] = x
    }
}

// MARK: water

let water = Bus()
do {
    var nl = [Float](repeating: 0, count: N), nr = [Float](repeating: 0, count: N)
    for i in 0..<N {
        nl[i] = Float(rng.range(-1, 1))
        nr[i] = Float(rng.range(-1, 1))
    }
    // a low rumble and a band of far-off hiss that comes and goes
    var bl = 0.0, br = 0.0, bl2 = 0.0, br2 = 0.0
    var hl1 = 0.0, hl2 = 0.0, hr1 = 0.0, hr2 = 0.0
    twice { i, keep in
        let t = Double(i) / SR
        let kLow = 1 - exp(-TWO_PI * 230 / SR)
        bl += kLow * (Double(nl[i]) - bl)
        bl2 += kLow * (bl - bl2)
        br += kLow * (Double(nr[i]) - br)
        br2 += kLow * (br - br2)

        // state-variable band-pass, centre drifting between 500 and 1100 Hz
        let fc = 800 + 300 * sin(TWO_PI * t / 96)
        let f = 2 * sin(Double.pi * fc / SR)
        let q = 0.9
        let hpL = Double(nl[i]) - hl2 - q * hl1
        hl1 += f * hpL
        hl2 += f * hl1
        let hpR = Double(nr[i]) - hr2 - q * hr1
        hr1 += f * hpR
        hr2 += f * hr1

        if keep {
            let rumble = 0.75 + 0.25 * sin(TWO_PI * t / 32 + 0.5)
            let w1 = 0.5 + 0.5 * sin(TWO_PI * t / 16)
            let w2 = 0.5 + 0.5 * sin(TWO_PI * t / 12 + 2.1)
            let wash = 0.25 + 0.75 * w1 * w1 * w2
            water.l[i] = Float(bl2 * 1.0 * rumble + hl1 * 0.1 * wash)
            water.r[i] = Float(br2 * 1.0 * rumble + hr1 * 0.1 * (0.25 + 0.75 * w2 * w2 * w1))
        }
    }
}

// MARK: glass notes

let bells = Bus()

func bell(at start: Double, midi: Double, vel: Double, pan: Double) {
    let f = hz(midi)
    let dur = 9.0
    let count = Int(dur * SR)
    let i0 = Int(start * SR)
    let parts: [(ratio: Double, amp: Double, tau: Double)] = [
        (1.0, 1.0, 2.6), (1.003, 0.6, 2.4), (2.0, 0.28, 1.3), (3.01, 0.10, 0.7), (4.2, 0.04, 0.4),
    ]
    let phases = parts.map { _ in rng.range(0, TWO_PI) }
    for n in 0..<count {
        let t = Double(n) / SR
        let attack = t < 0.018 ? 0.5 - 0.5 * cos(Double.pi * t / 0.018) : 1
        var s = 0.0
        for (k, p) in parts.enumerated() {
            s += p.amp * exp(-t / p.tau) * sin(TWO_PI * f * p.ratio * t + phases[k])
        }
        // let the very end fall to nothing
        let tail = t > dur - 1 ? (dur - t) : 1
        bells.add(i0 + n, Float(s * attack * tail * vel * 0.5), Float(pan))
    }
}

do {
    var t = 5.0
    while t < LOOP - 2 {
        let chord = chords[Int(t / chordLen) % chords.count]
        // tones of the chord under it, lifted into the upper octaves
        func pick() -> Double {
            var m = chord[1 + rng.int(chord.count - 1)]
            while m < 69 { m += 12 }
            if rng.uni() < 0.35 { m += 12 }
            return min(m, 91)
        }
        let pan = rng.range(-0.7, 0.7)
        let vel = rng.range(0.35, 0.8)
        let first = pick()
        bell(at: t, midi: first, vel: vel, pan: pan)
        if rng.uni() < 0.4 {
            let gap = rng.range(0.45, 1.1)
            var second = pick()
            if second == first { second = pick() }
            bell(at: t + gap, midi: second, vel: vel * 0.75, pan: -pan * 0.6)
            if rng.uni() < 0.35 {
                bell(at: t + gap * 2.1, midi: pick(), vel: vel * 0.55, pan: pan * 0.3)
            }
        }
        t += rng.range(4.5, 10.5)
    }
}

// an echo that crosses from side to side
let bellsEcho = Bus()
do {
    let d = Int(0.63 * SR)
    var bufL = [Float](repeating: 0, count: d), bufR = [Float](repeating: 0, count: d)
    var w = 0
    var lpL: Float = 0, lpR: Float = 0
    twice { i, keep in
        let inL = bells.l[i], inR = bells.r[i]
        let outL = bufL[w], outR = bufR[w]
        lpL += 0.25 * (outL - lpL)
        lpR += 0.25 * (outR - lpR)
        bufL[w] = inR * 0.6 + lpR * 0.46
        bufR[w] = inL * 0.6 + lpL * 0.46
        w = (w + 1) % d
        if keep {
            bellsEcho.l[i] = inL + outL
            bellsEcho.r[i] = inR + outR
        }
    }
}

// MARK: bubbles

let bubbles = Bus()
do {
    var t = 3.0
    while t < LOOP - 1 {
        let pan = rng.range(-0.8, 0.8)
        let big = rng.range(0, 1)
        var at = t
        for _ in 0..<(3 + rng.int(8)) {
            // small bubbles ring higher and shorter; the pitch rises as each one lifts
            let f0 = rng.range(480, 900) + 700 * rng.uni() * (1 - big)
            let tau = rng.range(0.012, 0.03) * (0.6 + 0.8 * big)
            let rise = rng.range(0.12, 0.3)
            let amp = rng.range(0.2, 0.6)
            let count = Int(tau * 7 * SR)
            let i0 = Int(at * SR)
            var ph = 0.0
            for n in 0..<count {
                let x = Double(n) / SR
                let f = f0 * (1 + rise * x / (tau * 4))
                ph += TWO_PI * f / SR
                let attack = min(1, x / 0.002)
                bubbles.add(i0 + n, Float(sin(ph) * exp(-x / tau) * attack * amp), Float(pan + rng.range(-0.02, 0.02)))
            }
            at += rng.range(0.035, 0.22)
        }
        t += rng.range(7, 16)
    }
}

// MARK: a call from far away

let calls = Bus()

func call(at start: Double, from m0: Double, peak m1: Double, to m2: Double, dur: Double, pan: Double) {
    let count = Int(dur * SR)
    let i0 = Int(start * SR)
    var ph = 0.0
    for n in 0..<count {
        let u = Double(n) / Double(count)
        // up to the peak in the first 40 %, then a long way down
        let m: Double
        if u < 0.4 {
            let x = u / 0.4
            m = m0 + (m1 - m0) * (x * x * (3 - 2 * x))
        } else {
            let x = (u - 0.4) / 0.6
            m = m1 + (m2 - m1) * (x * x * (3 - 2 * x))
        }
        let vib = 1 + 0.006 * sin(TWO_PI * 4.6 * Double(n) / SR) * u
        ph += TWO_PI * hz(m) * vib / SR
        let e = sin(Double.pi * u)
        let env = e * e
        let s = sin(ph) + 0.42 * sin(2 * ph + 0.4) + 0.2 * sin(3 * ph + 1.1) + 0.08 * sin(4 * ph)
        calls.add(i0 + n, Float(s * env * 0.3), Float(pan))
    }
}

call(at: 37, from: 50, peak: 57, to: 53, dur: 6.5, pan: -0.5)  // D3 up to A3, settling on F3
call(at: 46.5, from: 53, peak: 55, to: 50, dur: 5.0, pan: -0.3)
call(at: 109, from: 48, peak: 55, to: 52, dur: 7.0, pan: 0.55)
call(at: 163, from: 50, peak: 58, to: 57, dur: 6.0, pan: 0.2)
call(at: 171, from: 57, peak: 58, to: 50, dur: 7.5, pan: 0.0)

// MARK: the space around it

/// A large, dark room: eight delay lines feeding each other.
func reverb(_ send: Bus) -> Bus {
    let out = Bus()
    let lens = [2473, 2767, 3217, 3557, 3907, 4127, 4421, 4801]
    let rt60 = 8.5
    let gains = lens.map { Float(pow(10, -3 * Double($0) / (rt60 * SR))) }
    var lines = lens.map { [Float](repeating: 0, count: $0) }
    var idx = [Int](repeating: 0, count: 8)
    var damp = [Float](repeating: 0, count: 8)
    let dampK: Float = 0.32

    // short all-pass filters smear the attacks before they reach the lines
    let apLens = [347, 113, 241, 167]
    var ap = apLens.map { [Float](repeating: 0, count: $0) }
    var apIdx = [Int](repeating: 0, count: 4)
    @inline(__always) func allpass(_ k: Int, _ x: Float) -> Float {
        let d = ap[k][apIdx[k]]
        let y = d - 0.6 * x
        ap[k][apIdx[k]] = x + 0.6 * y
        apIdx[k] = (apIdx[k] + 1) % apLens[k]
        return y
    }

    let pre = Int(0.045 * SR)
    var preL = [Float](repeating: 0, count: pre), preR = [Float](repeating: 0, count: pre)
    var pw = 0
    var v = [Float](repeating: 0, count: 8)

    twice { i, keep in
        let dl = preL[pw], dr = preR[pw]
        preL[pw] = send.l[i]
        preR[pw] = send.r[i]
        pw = (pw + 1) % pre
        let inL = allpass(1, allpass(0, dl))
        let inR = allpass(3, allpass(2, dr))

        var sum: Float = 0
        for k in 0..<8 {
            let x = lines[k][idx[k]]
            damp[k] += dampK * (x - damp[k])
            v[k] = damp[k]
            sum += v[k]
        }
        let h = sum * 0.25  // Householder: each line hears all the others
        var oL: Float = 0, oR: Float = 0
        for k in 0..<8 {
            let fb = (v[k] - h) * gains[k]
            lines[k][idx[k]] = fb + (k & 1 == 0 ? inL : inR)
            idx[k] = (idx[k] + 1) % lens[k]
            if k & 1 == 0 { oL += v[k] } else { oR += v[k] }
        }
        if keep {
            out.l[i] = oL * 0.3
            out.r[i] = oR * 0.3
        }
    }
    return out
}

func report(_ name: String, _ b: Bus) {
    FileHandle.standardError.write(
        String(format: "  %-8@ %6.1f dB\n", name as NSString, 20 * log10(max(b.rms(), 1e-9))).data(using: .utf8)!)
}
FileHandle.standardError.write("levels (RMS):\n".data(using: .utf8)!)
report("pads", padsLP)
report("drone", drone)
report("water", water)
report("bells", bellsEcho)
report("bubbles", bubbles)
report("calls", calls)

let send = Bus()
padsLP.mix(into: send, gain: 0.36)
bellsEcho.mix(into: send, gain: 0.55)
bubbles.mix(into: send, gain: 0.3)
calls.mix(into: send, gain: 0.9)
water.mix(into: send, gain: 0.15)
let wet = reverb(send)
report("reverb", wet)

let master = Bus()
padsLP.mix(into: master, gain: 1.0)
drone.mix(into: master, gain: 0.08)
water.mix(into: master, gain: 0.5)
bellsEcho.mix(into: master, gain: 0.34)
bubbles.mix(into: master, gain: 0.16)
calls.mix(into: master, gain: 0.16)
wet.mix(into: master, gain: 0.7)

// heard through water: roll the top off, drop anything below hearing
do {
    var l1 = 0.0, l2 = 0.0, r1 = 0.0, r2 = 0.0
    var hl = 0.0, hr = 0.0
    let k = 1 - exp(-TWO_PI * 4200 / SR)
    let kh = 1 - exp(-TWO_PI * 45 / SR)
    let src = Bus()
    master.mix(into: src, gain: 1)
    twice { i, keep in
        l1 += k * (Double(src.l[i]) - l1)
        l2 += k * (l1 - l2)
        r1 += k * (Double(src.r[i]) - r1)
        r2 += k * (r1 - r2)
        hl += kh * (l2 - hl)
        hr += kh * (r2 - hr)
        if keep {
            master.l[i] = Float(l2 - hl)
            master.r[i] = Float(r2 - hr)
        }
    }
}

// level: bring the peaks to -3 dB, rounding off anything that sticks out
var peak: Float = 0
for i in 0..<N { peak = max(peak, max(abs(master.l[i]), abs(master.r[i]))) }
let rmsBefore = master.rms()
// aim for about -20 dB RMS, but never past the peak limit
let wantGain = Float(pow(10, -21.0 / 20) / max(rmsBefore, 1e-9))
let g = wantGain
@inline(__always) func soft(_ x: Float) -> Float {
    // linear up to 0.5, then bending towards 0.708
    let a = abs(x)
    if a <= 0.5 { return x }
    let y = 0.5 + 0.208 * tanh((a - 0.5) / 0.208)
    return x < 0 ? -y : y
}
var clipped = 0
for i in 0..<N {
    let a = master.l[i] * g, b = master.r[i] * g
    if abs(a) > 0.5 || abs(b) > 0.5 { clipped += 1 }
    master.l[i] = soft(a)
    master.r[i] = soft(b)
}
report("master", master)
FileHandle.standardError.write(
    String(
        format: "  peak before %.1f dB, gain %.1f dB, %d samples in the soft knee (%.3f %%)\n",
        20 * log10(Double(peak)), 20 * log10(Double(g)), clipped, 100 * Double(clipped) / Double(N)
    ).data(using: .utf8)!)

// how well the end meets the beginning, against an ordinary step inside
var inner: Float = 0
for i in stride(from: 1000, to: N - 1, by: 997) { inner = max(inner, abs(master.l[i + 1] - master.l[i])) }
let seam = abs(master.l[0] - master.l[N - 1])
FileHandle.standardError.write(
    String(format: "  seam step %.5f, largest ordinary step %.5f\n", seam, inner).data(using: .utf8)!)

// MARK: wav

let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "ambient.wav"
var data = Data(capacity: 44 + N * 4)
func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
data.append(contentsOf: Array("RIFF".utf8))
put32(UInt32(36 + N * 4))
data.append(contentsOf: Array("WAVEfmt ".utf8))
put32(16)
put16(1)
put16(2)
put32(UInt32(SR))
put32(UInt32(SR) * 4)
put16(4)
put16(16)
data.append(contentsOf: Array("data".utf8))
put32(UInt32(N * 4))
var pcm = [Int16](repeating: 0, count: N * 2)
for i in 0..<N {
    // triangular dither
    let dl = Float(rng.uni() - rng.uni()), dr = Float(rng.uni() - rng.uni())
    pcm[2 * i] = Int16(max(-32768, min(32767, (master.l[i] * 32767 + dl).rounded())))
    pcm[2 * i + 1] = Int16(max(-32768, min(32767, (master.r[i] * 32767 + dr).rounded())))
}
pcm.withUnsafeBytes { data.append(contentsOf: $0) }
try! data.write(to: URL(fileURLWithPath: path))
FileHandle.standardError.write("wrote \(path) (\(Int(LOOP)) s)\n".data(using: .utf8)!)
