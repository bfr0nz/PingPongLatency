import AppKit

let folder = URL(fileURLWithPath: ".build/Latency.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let factor = CGFloat(side) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
    let base = NSBezierPath(
      roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 196, yRadius: 196)
    let navy = NSColor(srgbRed: 0.025, green: 0.085, blue: 0.19, alpha: 1)
    let blue = NSColor(srgbRed: 0.04, green: 0.31, blue: 0.49, alpha: 1)
    NSGradient(starting: navy, ending: blue)!.draw(in: base, angle: 70)
    let line = NSBezierPath()
    line.move(to: NSPoint(x: 206, y: 492))
    for (x, y) in [(331, 492), (426, 715), (554, 309), (652, 492), (812, 492)] {
      line.line(to: NSPoint(x: x, y: y))
    }
    line.lineWidth = 58
    line.lineCapStyle = .round
    line.lineJoinStyle = .round
    NSColor(srgbRed: 0.23, green: 1, blue: 0.84, alpha: 1).setStroke()
    line.stroke()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: 744, y: 424, width: 136, height: 136)).fill()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent(name))
  }
}
