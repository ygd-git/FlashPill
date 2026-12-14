#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("FlashPillIcon_\(UUID().uuidString).iconset", isDirectory: true)

try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    ctx.scaleBy(x: s / 1024, y: s / 1024)
    func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }
    func gradient(_ colors: [Int], from: CGPoint, to: CGPoint) {
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors.map { color($0) } as CFArray, locations: nil)!
        ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    let tile = CGPath(roundedRect: CGRect(x: 84, y: 84, width: 856, height: 856),
                      cornerWidth: 199, cornerHeight: 199, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -13), blur: 24, color: color(0x11111a, 0.31))
    ctx.setFillColor(color(0x131318)); ctx.addPath(tile); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    gradient([0x34343c,0x18181e,0x0b0b0f], from: CGPoint(x: 350,y: 940), to: CGPoint(x: 600,y: 80))
    ctx.addPath(tile); ctx.setLineWidth(9); ctx.setStrokeColor(color(0xffffff, 0.14)); ctx.strokePath()
    ctx.restoreGState()

    // A warm ceramic capsule with an inset counterclockwise rewind arrow.
    ctx.translateBy(x: 512, y: 512)
    ctx.rotate(by: .pi * 0.205)
    let pill = CGPath(roundedRect: CGRect(x: -345, y: -175, width: 690, height: 350),
                      cornerWidth: 175, cornerHeight: 175, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 27, color: color(0, 0.50))
    ctx.addPath(pill); ctx.setFillColor(color(0xff482e)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(pill); ctx.clip()
    gradient([0xff8754,0xff5134,0xfe3624,0xe92415], from: CGPoint(x: 25,y: 180), to: CGPoint(x: 84,y: -182))
    ctx.saveGState()
    ctx.clip(to: CGRect(x: -345, y: -180, width: 334, height: 360))
    gradient([0xffffff,0xfff9ee,0xe1dacd], from: CGPoint(x: -130,y: 115), to: CGPoint(x: -182,y: -178))
    ctx.restoreGState()
    ctx.setFillColor(color(0x19191e));ctx.fill(CGRect(x: -12,y: -180,width: 24,height: 360))
    ctx.setStrokeColor(color(0xffffff,0.20)); ctx.setLineWidth(10);ctx.addPath(pill);ctx.strokePath()
    ctx.restoreGState()
    ctx.translateBy(x: 162, y: 0)
    ctx.rotate(by: -.pi * 0.205)
    ctx.setStrokeColor(color(0xfffbf3));ctx.setLineWidth(38);ctx.setLineCap(.round);ctx.setLineJoin(.round)
    ctx.addArc(center: .zero, radius: 85, startAngle: .pi * 1.07, endAngle: .pi * 2.78, clockwise: false)
    ctx.strokePath()
    ctx.move(to: CGPoint(x:-70,y:108));ctx.addLine(to: CGPoint(x:-72,y:41))
    ctx.addLine(to: CGPoint(x:-6,y:42));ctx.strokePath()
    ctx.setFillColor(color(0x222227))
    ctx.rotate(by: .pi * 0.205)
    ctx.fillEllipse(in: CGRect(x: -401,y: -64,width:128,height:128))

    return rep.representation(using: .png, properties: [:])
}

if CommandLine.arguments.count == 3, let data = renderIcon(size: 512) {
    try data.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, filename) in sizes {
    if let data = renderIcon(size: px) {
        try data.write(to: tempDir.appendingPathComponent(filename))
    }
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", tempDir.path, "-o", outputPath]
try process.run()
process.waitUntilExit()
if process.terminationStatus != 0 {
    fputs("iconutil failed with status \(process.terminationStatus)\n", stderr)
    exit(1)
}
