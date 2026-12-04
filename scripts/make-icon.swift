import AppKit
import Foundation
let root = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
for size in [16, 32, 64, 128, 256, 512, 1024] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
    context.cgContext.clear(CGRect(x: 0, y: 0, width: size, height: size))
    context.cgContext.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let rect = NSRect(x: 64, y: 64, width: 896, height: 896)
    let shape = NSBezierPath(roundedRect: rect, xRadius: 210, yRadius: 210)
    NSGradient(starting: NSColor(red: 0, green: 0.36, blue: 0.75, alpha: 1), ending: NSColor(red: 0, green: 0.12, blue: 0.29, alpha: 1))!.draw(in: shape, angle: 60)
    NSColor(red: 0.38, green: 0.79, blue: 1, alpha: 0.35).setStroke()
    let arc = NSBezierPath(); arc.appendArc(withCenter: NSPoint(x: 510, y: 530), radius: 335, startAngle: 25, endAngle: 155); arc.lineWidth = 3; arc.stroke()
    let bolt = NSBezierPath(); bolt.move(to: NSPoint(x: 620, y: 860)); bolt.line(to: NSPoint(x: 310, y: 440)); bolt.line(to: NSPoint(x: 495, y: 440)); bolt.line(to: NSPoint(x: 420, y: 160)); bolt.line(to: NSPoint(x: 745, y: 590)); bolt.line(to: NSPoint(x: 560, y: 590)); bolt.close()
    NSColor.white.setFill(); bolt.fill()
    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: root.appendingPathComponent("\(size).png"))
}
