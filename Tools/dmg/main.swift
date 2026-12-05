// Draws the background of the disk image window: a dimmed reef frame, the
// two lines of instructions and an arrow from the saver to the folder.
// usage: dmg-background <frame.png> <out.png> <scale>
import AppKit

let args = CommandLine.arguments
guard args.count == 4, let frame = NSImage(contentsOfFile: args[1]), let scale = Double(args[3]) else {
    FileHandle.standardError.write("usage: dmg-background <frame.png> <out.png> <scale>\n".data(using: .utf8)!)
    exit(2)
}

// the window is 660x420 points; icons sit at x 180 and 480, y 215 from the top
let w = 660.0, h = 420.0
let px = NSSize(width: w * scale, height: h * scale)
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(px.width), pixelsHigh: Int(px.height),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: w, height: h)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

frame.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
NSColor(calibratedWhite: 0, alpha: 0.62).setFill()
NSRect(x: 0, y: 0, width: w, height: h).fill(using: .sourceOver)

func line(_ text: String, size: CGFloat, weight: NSFont.Weight, y: Double, alpha: CGFloat) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor(calibratedWhite: 1, alpha: alpha),
        .paragraphStyle: style,
    ]
    // y is measured from the top, like Finder icon positions
    (text as NSString).draw(
        in: NSRect(x: 0, y: h - y - size * 1.4, width: w, height: size * 1.6), withAttributes: attrs)
}

line("Double-click Asciine to install it", size: 20, weight: .semibold, y: 48, alpha: 0.95)
line("System Settings opens with the screen saver selected", size: 13, weight: .regular, y: 80, alpha: 0.75)
line("or drag it onto the Screen Savers folder", size: 13, weight: .regular, y: 330, alpha: 0.75)

let arrow = NSBezierPath()
let ay = h - 215
arrow.move(to: NSPoint(x: 268, y: ay))
arrow.line(to: NSPoint(x: 392, y: ay))
arrow.move(to: NSPoint(x: 378, y: ay + 10))
arrow.line(to: NSPoint(x: 392, y: ay))
arrow.line(to: NSPoint(x: 378, y: ay - 10))
arrow.lineWidth = 3
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
NSColor(calibratedWhite: 1, alpha: 0.8).setStroke()
arrow.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
