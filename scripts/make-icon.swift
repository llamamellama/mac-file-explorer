// Draws the app icon and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
// The folder is replaced, so refuse anything that isn't an .iconset folder.
guard out.pathExtension == "iconset" else {
    FileHandle.standardError.write("The output must be a folder ending in .iconset\n".data(using: .utf8)!)
    exit(2)
}
try? FileManager.default.removeItem(at: out)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let tile = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(calibratedRed: 0.17, green: 0.52, blue: 0.98, alpha: 1),
                        NSColor(calibratedRed: 0.05, green: 0.30, blue: 0.80, alpha: 1)])!.draw(in: tile, angle: -90)

    // Folder
    let f = NSRect(x: rect.minX + rect.width * 0.14, y: rect.minY + rect.height * 0.2,
                   width: rect.width * 0.62, height: rect.height * 0.46)
    let tab = NSBezierPath(roundedRect: NSRect(x: f.minX, y: f.maxY - f.height * 0.06, width: f.width * 0.42, height: f.height * 0.2),
                           xRadius: f.height * 0.06, yRadius: f.height * 0.06)
    NSColor(calibratedRed: 1.0, green: 0.80, blue: 0.30, alpha: 1).setFill()
    tab.fill()
    let body = NSBezierPath(roundedRect: f, xRadius: f.height * 0.08, yRadius: f.height * 0.08)
    NSGradient(colors: [NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.42, alpha: 1),
                        NSColor(calibratedRed: 0.98, green: 0.72, blue: 0.20, alpha: 1)])!.draw(in: body, angle: -90)

    // Magnifying glass
    let r = rect.width * 0.17
    let c = NSPoint(x: rect.minX + rect.width * 0.66, y: rect.minY + rect.height * 0.42)
    let handle = NSBezierPath()
    handle.move(to: NSPoint(x: c.x + r * 0.7, y: c.y - r * 0.7))
    handle.line(to: NSPoint(x: c.x + r * 1.75, y: c.y - r * 1.75))
    handle.lineWidth = r * 0.42
    handle.lineCapStyle = .round
    NSColor(white: 0.15, alpha: 1).setStroke()
    handle.stroke()
    let lens = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    NSColor(white: 1, alpha: 0.85).setFill()
    lens.fill()
    lens.lineWidth = r * 0.3
    NSColor(white: 0.15, alpha: 1).setStroke()
    lens.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try draw(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
