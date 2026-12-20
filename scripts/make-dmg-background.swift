// Draws the background of the installer window: an arrow from the app to
// the Applications folder, and one line of instructions.
// Usage: swift scripts/make-dmg-background.swift <out-1x.png> <out-2x.png>
//
// The layout matches make-dmg.sh: a 640-point-wide window with 128-point icons
// centered at (170, 180) and (470, 180), measured from the top left. The image
// is a little taller than the window, so it fills it however Finder counts
// the title bar.
import AppKit

let width: CGFloat = 640, height: CGFloat = 440
let iconY: CGFloat = 180
let appX: CGFloat = 170, appsX: CGFloat = 470

func draw(scale: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // AppKit draws from the bottom left; the layout is measured from the top.
    func y(_ top: CGFloat) -> CGFloat { height - top }

    NSGradient(colors: [NSColor(calibratedRed: 0.97, green: 0.98, blue: 1.00, alpha: 1),
                        NSColor(calibratedRed: 0.90, green: 0.93, blue: 0.97, alpha: 1)])!
        .draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

    // Arrow between the two icons.
    let arrowColor = NSColor(calibratedRed: 0.45, green: 0.55, blue: 0.68, alpha: 1)
    let startX = appX + 90, endX = appsX - 90, mid = y(iconY)
    let shaft = NSBezierPath()
    shaft.move(to: NSPoint(x: startX, y: mid))
    shaft.line(to: NSPoint(x: endX - 18, y: mid))
    shaft.lineWidth = 10
    shaft.lineCapStyle = .round
    arrowColor.setStroke()
    shaft.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: endX, y: mid))
    head.line(to: NSPoint(x: endX - 30, y: mid + 22))
    head.line(to: NSPoint(x: endX - 30, y: mid - 22))
    head.close()
    arrowColor.setFill()
    head.fill()

    // Instructions under the icon labels.
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let text = NSAttributedString(string: "Drag Mac File Explorer onto the Applications folder to install it.", attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor(calibratedRed: 0.20, green: 0.25, blue: 0.32, alpha: 1),
        .paragraphStyle: style,
    ])
    text.draw(in: NSRect(x: 40, y: y(330), width: width - 80, height: 24))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("Usage: make-dmg-background.swift <out-1x.png> <out-2x.png>\n".data(using: .utf8)!)
    exit(2)
}
try draw(scale: 1).write(to: URL(fileURLWithPath: args[1]))
try draw(scale: 2).write(to: URL(fileURLWithPath: args[2]))
