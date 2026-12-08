import AsciineRenderToolSupport
import Foundation
import ImageIO
import UniformTypeIdentifiers

func offscreenImage(_ pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    var bitmap = pixels
    let image = bitmap.withUnsafeMutableBytes { raw in
        CGContext(
            data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
    }
    guard let image else { throw offscreenFailure("Invalid pixel buffer.") }
    return image
}

func writeOffscreenPNG(_ pixels: [UInt8], width: Int, height: Int, to url: URL) throws {
    try writeOffscreenPNG(offscreenImage(pixels, width: width, height: height), to: url)
}

func writeOffscreenPNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw offscreenFailure("Could not create PNG at \(url.path).") }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw offscreenFailure("Could not write PNG at \(url.path).") }
}
