// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
// Draws the app icon: a clip in front of a screenshot. Usage: swift tools/icon.swift OUT.iconset
import AppKit
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func color(_ h: UInt32, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
func card(_ r: NSRect, _ turn: CGFloat, _ draw: (NSRect) -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform()
    t.translateX(by: r.midX, yBy: r.midY); t.rotate(byDegrees: turn); t.translateX(by: -r.midX, yBy: -r.midY); t.concat()
    let s = NSShadow(); s.shadowColor = color(0x001030, 0.35); s.shadowBlurRadius = 34; s.shadowOffset = .init(width: 0, height: -14); s.set()
    let p = NSBezierPath(roundedRect: r, xRadius: 46, yRadius: 46)
    NSColor.white.setFill(); p.fill()
    NSShadow().set()
    let inner = r.insetBy(dx: 22, dy: 22)
    NSBezierPath(roundedRect: inner, xRadius: 28, yRadius: 28).addClip()
    draw(inner)
    NSGraphicsContext.restoreGraphicsState()
}
let master = NSImage(size: .init(width: 1024, height: 1024), flipped: false) { _ in
    let body = NSBezierPath(roundedRect: .init(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: color(0x2F7BFF), ending: color(0x0A2A8C))!.draw(in: body, angle: -90)
    card(.init(x: 210, y: 420, width: 470, height: 330), 7) { r in
        NSGradient(starting: color(0xFFC46B), ending: color(0xF0567A))!.draw(in: r, angle: -90)
        color(0xFFF3D6).setFill(); NSBezierPath(ovalIn: .init(x: r.minX + 70, y: r.maxY - 130, width: 84, height: 84)).fill()
    }
    card(.init(x: 330, y: 262, width: 490, height: 346), -4) { r in
        NSGradient(starting: color(0x6FD3FF), ending: color(0x1B4FCB))!.draw(in: r, angle: -90)
        let hill = NSBezierPath(); hill.move(to: .init(x: r.minX, y: r.minY)); hill.line(to: .init(x: r.minX, y: r.minY + 90))
        hill.curve(to: .init(x: r.maxX, y: r.minY + 70), controlPoint1: .init(x: r.minX + 150, y: r.minY + 210), controlPoint2: .init(x: r.minX + 260, y: r.minY - 10))
        hill.line(to: .init(x: r.maxX, y: r.minY)); hill.close(); color(0x0B2E86, 0.75).setFill(); hill.fill()
        color(0xFFFFFF, 0.95).setFill()
        let c = NSPoint(x: r.midX, y: r.midY), tri = NSBezierPath()
        tri.move(to: .init(x: c.x - 48, y: c.y + 70)); tri.line(to: .init(x: c.x + 78, y: c.y)); tri.line(to: .init(x: c.x - 48, y: c.y - 70)); tri.close()
        tri.lineJoinStyle = .round; tri.lineWidth = 22; NSColor.white.setStroke(); tri.stroke(); tri.fill()
    }
    return true
}
for s in [16, 32, 128, 256, 512] { for k in [1, 2] {
    let px = s * k, rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep); NSGraphicsContext.current!.imageInterpolation = .high
    master.draw(in: .init(x: 0, y: 0, width: px, height: px)); NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png"))
} }
