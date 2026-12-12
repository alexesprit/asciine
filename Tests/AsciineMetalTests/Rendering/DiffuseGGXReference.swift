import Foundation
import simd

/// Double-precision hemisphere reference with a +Z normal and no geometric clipping.
enum DiffuseGGXReference {
    static func attenuation(_ cosine: Double) -> Double {
        1 - pow(1 - cosine / 2, 5)
    }

    static func fresnel(_ f0: SIMD3<Double>, _ cosine: Double) -> SIMD3<Double> {
        f0 + (1 - f0) * pow(1 - cosine, 5)
    }

    static func diffuseProbability(pigment: SIMD3<Double>, f0: SIMD3<Double>, co: Double) -> Double {
        let complement = (1 - f0) * attenuation(co)
        let luma = SIMD3(0.2126, 0.7152, 0.0722)
        let diffuse = simd_dot(luma, pigment * complement)
        return diffuse / (diffuse + simd_dot(luma, 1 - complement))
    }

    static func evaluate(
        pigment: SIMD3<Double>, f0: SIMD3<Double>, alpha: Double, view: SIMD3<Double>, toward: SIMD3<Double>
    ) -> (brdf: SIMD3<Double>, pdf: Double) {
        let co = view.z, ci = toward.z
        let diffuse = pigment * (1 - f0) * (28 / (23 * Double.pi) * attenuation(co) * attenuation(ci))
        let pd = diffuseProbability(pigment: pigment, f0: f0, co: co)
        let cosinePDF = pd * ci / .pi
        guard alpha > 0 else { return (diffuse, cosinePDF) }
        let half = simd_normalize(view + toward)
        let a2 = alpha * alpha
        let d = a2 / (.pi * pow(1 + (a2 - 1) * half.z * half.z, 2))
        func lambda(_ cosine: Double) -> Double {
            (sqrt(1 + a2 * (1 / (cosine * cosine) - 1)) - 1) / 2
        }
        let visibility = 1 / (1 + lambda(co) + lambda(ci))
        let specular = fresnel(f0, simd_dot(view, half)) * (d * visibility / (4 * co * ci))
        let visibleNormalPDF = d / (4 * co * (1 + lambda(co)))
        return (diffuse + specular, cosinePDF + (1 - pd) * visibleNormalPDF)
    }

    static func furnace(pigment: SIMD3<Double>, f0: SIMD3<Double>, alpha: Double, co: Double) -> SIMD3<Double> {
        let view = SIMD3(sqrt(1 - co * co), 0, co)
        let steps = 128
        var sum = SIMD3<Double>.zero
        for row in 0..<steps {
            let ci = (Double(row) + 0.5) / Double(steps)
            let radius = sqrt(1 - ci * ci)
            for column in 0..<(2 * steps) {
                let phi = Double.pi * (Double(column) + 0.5) / Double(steps)
                let toward = SIMD3(radius * cos(phi), radius * sin(phi), ci)
                sum += evaluate(pigment: pigment, f0: f0, alpha: alpha, view: view, toward: toward).brdf * ci
            }
        }
        let finite = sum * (Double.pi / Double(steps * steps))
        return alpha == 0 ? finite + fresnel(f0, co) : finite
    }
}
