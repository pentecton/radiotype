// Draws the background of the disk image window from Resources/dmg/background.svg into two PNG files,
// at 1x and 2x. scripts/make-dmg-layout.sh runs it and joins the two into Resources/dmg/background.tiff:
//   swift scripts/make-dmg-background.swift <background.svg> <out-folder>
// The window is 600 x 400 points (the content of the window, without its title bar).
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: make-dmg-background.swift <background.svg> <out-folder>\n".utf8))
    exit(2)
}
guard let svg = NSImage(contentsOf: URL(fileURLWithPath: args[1])), svg.isValid else {
    FileHandle.standardError.write(Data("error: cannot draw \(args[1])\n".utf8))
    exit(1)
}
let out = URL(fileURLWithPath: args[2], isDirectory: true)
let width = 600, height = 400

for scale in [1, 2] {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
    // The size in points: so the 2x file reads as a Retina picture of the same window, not a larger one.
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    svg.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
    try png.write(to: out.appendingPathComponent(scale == 1 ? "background.png" : "background@2x.png"))
}
