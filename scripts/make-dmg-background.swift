// Draws the background of the installer window: an arrow from the app to
// the Applications folder, and three numbered steps: drag, open, and give
// search access. Pass --notarized for a build that opens without a warning,
// which leaves out the Open Anyway instructions.
// Usage: swift scripts/make-dmg-background.swift <out-1x.png> <out-2x.png> [--notarized]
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

    // Numbered steps under the icon labels.
    let ink = NSColor(calibratedRed: 0.20, green: 0.25, blue: 0.32, alpha: 1)
    let open = notarized
        ? "Open it from Applications."
        : "Open it from Applications. If macOS says it can't check the app, click Done, then open System Settings › Privacy & Security and click Open Anyway."
    let steps = [
        "Drag Mac File Explorer onto the Applications folder.",
        open,
        "In the welcome screen, allow Full Disk Access so search can find every file.",
    ]
    var top: CGFloat = 288
    for (i, step) in steps.enumerated() {
        let style = NSMutableParagraphStyle()
        style.headIndent = 22
        style.lineSpacing = 1
        let line = NSMutableAttributedString(string: "\(i + 1)\t", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: arrowColor,
        ])
        line.append(NSAttributedString(string: step, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: i == 0 ? .semibold : .regular), .foregroundColor: ink,
        ]))
        style.tabStops = [NSTextTab(textAlignment: .left, location: 22)]
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        let box = NSRect(x: 70, y: 0, width: width - 140, height: 200)
        let needed = line.boundingRect(with: box.size, options: [.usesLineFragmentOrigin]).height.rounded(.up)
        line.draw(with: NSRect(x: box.minX, y: y(top) - needed, width: box.width, height: needed),
                  options: [.usesLineFragmentOrigin])
        top += needed + 8
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments.filter { $0 != "--notarized" }
let notarized = CommandLine.arguments.contains("--notarized")
guard args.count == 3 else {
    FileHandle.standardError.write("Usage: make-dmg-background.swift <out-1x.png> <out-2x.png> [--notarized]\n".data(using: .utf8)!)
    exit(2)
}
try draw(scale: 1).write(to: URL(fileURLWithPath: args[1]))
try draw(scale: 2).write(to: URL(fileURLWithPath: args[2]))
