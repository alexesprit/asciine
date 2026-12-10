import AppKit
import AsciineRenderToolSupport
import ImageIO
import Metal
import UniformTypeIdentifiers

@testable import AsciineEngine

/// Experimental, SDR reference input. Rows are top-to-bottom; RGB is premultiplied
/// linear sRGB, so transparency contributes black without inventing a backdrop.
struct ReferenceImage {
    let width, height: Int
    let pixels: [SIMD4<Float>]
    let image: CGImage

    init(url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let type = CGImageSourceGetType(source) as String?,
            [UTType.png.identifier, UTType.jpeg.identifier].contains(type),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, Double(width) * Double(height) <= 40_000_000,
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                ] as CFDictionary)
        else { throw offscreenFailure("Expected a readable PNG or JPEG of at most 40 million pixels.") }
        self.width = image.width
        self.height = image.height
        var pixels = [SIMD4<Float>](repeating: .zero, count: image.width * image.height)
        let converted = pixels.withUnsafeMutableBytes { bytes -> CGImage? in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 32, bytesPerRow: image.width * 16,
                    space: CGColorSpace(name: CGColorSpace.linearSRGB)!,
                    bitmapInfo: CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                        | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            // Flatten transparency over black in the same linear domain used by
            // sampling, so the comparison source does not acquire sRGB blending.
            context.setBlendMode(.destinationOver)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context.makeImage()
        }
        guard let converted else { throw offscreenFailure("Could not convert input to linear sRGB.") }
        self.image = converted
        self.pixels = pixels
    }

    /// Aspect-fit in output pixels, with black letterboxing. The same transform
    /// maps padded grid cells, including partial cells outside the output bounds.
    func fittedRect(in size: CGSize) -> CGRect {
        let factor = min(size.width / CGFloat(width), size.height / CGFloat(height))
        let fitted = CGSize(width: CGFloat(width) * factor, height: CGFloat(height) * factor)
        return CGRect(
            x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
            width: fitted.width, height: fitted.height)
    }

    func sample(_ rect: CGRect, method: ReferenceSampling) -> SIMD3<Float> {
        if method == .center {
            let x = Int(floor(rect.midX)), y = Int(floor(rect.midY))
            guard (0..<width).contains(x), (0..<height).contains(y) else { return .zero }
            let color = pixels[y * width + x]
            return SIMD3(color.x, color.y, color.z)
        }
        // Exact box integration of piecewise-constant source pixels in linear light.
        // Divide by the full footprint, retaining black outside the fitted image.
        let x0 = max(0, Int(floor(rect.minX))), x1 = min(width, Int(ceil(rect.maxX)))
        let y0 = max(0, Int(floor(rect.minY))), y1 = min(height, Int(ceil(rect.maxY)))
        guard x1 > x0, y1 > y0 else { return .zero }
        var sum = SIMD3<Double>.zero
        for y in y0..<y1 {
            let wy = min(Double(y + 1), rect.maxY) - max(Double(y), rect.minY)
            for x in x0..<x1 {
                let wx = min(Double(x + 1), rect.maxX) - max(Double(x), rect.minX)
                let color = pixels[y * width + x]
                sum += SIMD3(Double(color.x), Double(color.y), Double(color.z)) * (wx * wy)
            }
        }
        return SIMD3<Float>(sum / Double(rect.width * rect.height))
    }
}

enum ReferenceSampling: String, CaseIterable {
    case center, area
}

/// Maps image luminance to measured Classic atlas ink. The production scalar
/// styles already remap these same indices by ink; no material semantics apply.
struct ReferenceGlyphs {
    let coverage: [Int]

    init(atlas: MTLTexture, metrics: GridMetrics) {
        var mask = [UInt8](repeating: 0, count: atlas.width * atlas.height)
        atlas.getBytes(
            &mask, bytesPerRow: atlas.width,
            from: MTLRegionMake2D(0, 0, atlas.width, atlas.height), mipmapLevel: 0)
        coverage = (0..<96).map { index in
            (0..<metrics.cellH).reduce(0) { sum, y in
                let start = y * atlas.width + index * metrics.cellW
                return sum + mask[start..<(start + metrics.cellW)].reduce(0) { $0 + Int($1) }
            }
        }
    }

    func index(for color: SIMD3<Float>) -> Int {
        let luminance = max(0, min(1, color.x * 0.2126 + color.y * 0.7152 + color.z * 0.0722))
        // Perceptual spacing, independent of source hue. Ties retain atlas order.
        return GlyphMasks.nearest(to: Int(sqrt(luminance) * 65535), sourceMax: 65535, candidates: coverage)
    }
}
