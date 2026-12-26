#!/usr/bin/env swift
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "AppIcon.png"

let size = CGSize(width: 1024, height: 1024)
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size.width),
    pixelsHigh: Int(size.height),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// Rounded squircle background
let inset: CGFloat = 72
let rect = CGRect(x: inset, y: inset, width: size.width - inset * 2, height: size.height - inset * 2)
let path = NSBezierPath(roundedRect: rect, xRadius: 210, yRadius: 210)
path.addClip()

// Deep blue-teal gradient
let colors = [
    NSColor(calibratedRed: 0.06, green: 0.14, blue: 0.28, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.05, green: 0.34, blue: 0.48, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.09, green: 0.56, blue: 0.58, alpha: 1.0).cgColor
] as CFArray
let space = CGColorSpaceCreateDeviceRGB()
let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0.0, 0.55, 1.0])!
cg.drawLinearGradient(grad, start: CGPoint(x: 100, y: 950), end: CGPoint(x: 924, y: 100), options: [])

// Subtle radar rings
cg.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
cg.setLineWidth(6)
for r in [160.0, 270.0, 380.0] {
    cg.strokeEllipse(in: CGRect(x: 512 - r, y: 512 - r, width: r * 2, height: r * 2))
}

// Shield outline
let shield = NSBezierPath()
shield.move(to: CGPoint(x: 512, y: 810))
shield.line(to: CGPoint(x: 745, y: 725))
shield.curve(to: CGPoint(x: 512, y: 225), controlPoint1: CGPoint(x: 745, y: 450), controlPoint2: CGPoint(x: 635, y: 295))
shield.curve(to: CGPoint(x: 279, y: 725), controlPoint1: CGPoint(x: 389, y: 295), controlPoint2: CGPoint(x: 279, y: 450))
shield.close()

NSColor.white.withAlphaComponent(0.14).setFill()
shield.fill()
NSColor.white.withAlphaComponent(0.92).setStroke()
shield.lineWidth = 22
shield.lineJoinStyle = .round
shield.stroke()

// Heartbeat / Network pulse line across center
let pulse = NSBezierPath()
pulse.move(to: CGPoint(x: 335, y: 520))
pulse.line(to: CGPoint(x: 425, y: 520))
pulse.line(to: CGPoint(x: 468, y: 635))
pulse.line(to: CGPoint(x: 530, y: 405))
pulse.line(to: CGPoint(x: 575, y: 565))
pulse.line(to: CGPoint(x: 615, y: 520))
pulse.line(to: CGPoint(x: 690, y: 520))
NSColor(calibratedRed: 0.35, green: 0.98, blue: 0.72, alpha: 1.0).setStroke()
pulse.lineWidth = 26
pulse.lineCapStyle = .round
pulse.lineJoinStyle = .round
pulse.stroke()

// Glowing center-top green status dot
let dotRect = CGRect(x: 482, y: 690, width: 60, height: 60)
NSColor(calibratedRed: 0.25, green: 0.95, blue: 0.58, alpha: 1.0).setFill()
NSBezierPath(ovalIn: dotRect).fill()

NSGraphicsContext.restoreGraphicsState()

let pngData = rep.representation(using: .png, properties: [:])!
try pngData.write(to: URL(fileURLWithPath: outPath))
print("Generated icon PNG at \(outPath)")
