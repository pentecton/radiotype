// Draws the app icon from Resources/AppIcon.svg into an .iconset folder, for iconutil.
// bundle.sh runs it: swift scripts/make-icon.swift <icon.svg> <out.iconset>
// The SVG is the only source of the icon; the repository holds no icon bitmaps.
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <icon.svg> <out.iconset>\n".utf8))
    exit(2)
}
guard let svg = NSImage(contentsOf: URL(fileURLWithPath: args[1])), svg.isValid else {
    FileHandle.standardError.write(Data("error: cannot draw \(args[1])\n".utf8))
    exit(1)
}
let out = URL(fileURLWithPath: args[2], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

// The ten images that iconutil expects: 16, 32, 128, 256 and 512 points, each at 1x and 2x.
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        svg.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try png.write(to: out.appendingPathComponent(name))
    }
}
