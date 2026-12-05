#!/usr/bin/env swift
// Generates the Alfos app icon, the "auditable eye": an iris ring with an amber
// pupil, the same language as the menu-bar mark (ring = autonomy aperture, amber
// dot = it watches / needs you). Draws each AppIcon.appiconset size natively so
// it's crisp at 16px and 1024px alike. Run: swift scripts/make-icon.swift
import AppKit

let outDir = CommandLine.arguments.dropFirst().first
    ?? "Sources/AlfosApp/Assets.xcassets/AppIcon.appiconset"

// filename -> pixel size
let slots: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

func draw(_ s: CGFloat) {
    let small = s <= 32
    // --- tile: rounded rect with a deep slate gradient ---
    let margin = s * 0.045
    let tile = NSRect(x: margin, y: margin, width: s - 2 * margin, height: s - 2 * margin)
    let radius = tile.width * 0.2235
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)
    let top = NSColor(srgbRed: 0.17, green: 0.19, blue: 0.24, alpha: 1)
    let bot = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 1)
    NSGradient(starting: top, ending: bot)?.draw(in: tilePath, angle: -90)

    let c = NSPoint(x: tile.midX, y: tile.midY)
    func circle(_ r: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    // --- amber glow behind the pupil for depth (skip at tiny sizes) ---
    let amber = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 1)
    if !small {
        amber.withAlphaComponent(0.20).setFill()
        circle(s * 0.17).fill()
    }

    // --- iris: outer ring (+ a finer mid ring on larger sizes) ---
    NSColor.white.withAlphaComponent(0.92).setStroke()
    let outer = circle(s * 0.30)
    outer.lineWidth = s * (small ? 0.06 : 0.045)
    outer.stroke()
    if !small {
        NSColor.white.withAlphaComponent(0.45).setStroke()
        let mid = circle(s * 0.205)
        mid.lineWidth = s * 0.02
        mid.stroke()
    }

    // --- pupil: amber dot ---
    amber.setFill()
    circle(s * (small ? 0.13 : 0.115)).fill()

    // --- catchlight: the dot that makes it read as an eye/lens ---
    if !small {
        NSColor.white.withAlphaComponent(0.95).setFill()
        let g = s * 0.035
        NSBezierPath(ovalIn: NSRect(x: c.x - s * 0.045 - g, y: c.y + s * 0.05 - g,
                                    width: 2 * g, height: 2 * g)).fill()
    }
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw(CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var cache: [Int: Data] = [:]
for (name, px) in slots {
    let data = cache[px] ?? render(px)
    cache[px] = data
    try! data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    print("wrote \(name) (\(px)px)")
}
print("done")
