// Draws the app icon: the brain SF Symbol, white, on a blue-to-indigo rounded square, the
// shape and margins of a macOS app icon. scripts/release.sh runs it and turns the PNGs into
// AppIcon.icns with iconutil. Nothing is downloaded: the symbol comes from the system.
//
//   swift scripts/icon.swift <dir>.iconset
//   swift scripts/icon.swift docs/icon.png      one 256 pixel PNG, the logo in README.md
import AppKit

let target = URL(fileURLWithPath: CommandLine.arguments[1])

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(pixels) / 1024
    // Apple's macOS icon grid: an 824 point square with 185 point corners inside 1024.
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(srgbRed: 0.25, green: 0.55, blue: 1, alpha: 1),
               ending: NSColor(srgbRed: 0.35, green: 0.25, blue: 0.85, alpha: 1))!.draw(in: shape, angle: -90)
    let config = NSImage.SymbolConfiguration(pointSize: 470 * s, weight: .medium)
        .applying(.init(paletteColors: [.white]))
    let brain = NSImage(systemSymbolName: "brain", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    brain.draw(in: NSRect(x: tile.midX - brain.size.width / 2, y: tile.midY - brain.size.height / 2,
                          width: brain.size.width, height: brain.size.height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

if target.pathExtension == "png" {
    try png(pixels: 256).write(to: target)
    exit(0)
}
let folder = target
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: folder.appending(path: "icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: folder.appending(path: "icon_\(points)x\(points)@2x.png"))
}
