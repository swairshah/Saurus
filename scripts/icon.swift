import AppKit

let directory = URL(fileURLWithPath: ".build/Saurus.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for scale in 1...2 {
    let n = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = c
    c.cgContext.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    let base = NSBezierPath(
      roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(white: 0.29, alpha: 1), ending: NSColor(white: 0.07, alpha: 1))!
      .draw(in: base, angle: -90)
    NSColor(white: 0.52, alpha: 1).setStroke()
    base.lineWidth = 6
    base.stroke()
    let mark = NSBezierPath()
    mark.move(to: CGPoint(x: 282, y: 676))
    mark.line(to: CGPoint(x: 470, y: 514))
    mark.line(to: CGPoint(x: 282, y: 352))
    mark.move(to: CGPoint(x: 539, y: 350))
    mark.line(to: CGPoint(x: 735, y: 350))
    mark.lineWidth = 78
    mark.lineCapStyle = .round
    mark.lineJoinStyle = .round
    NSColor(red: 0.66, green: 0.92, blue: 0.62, alpha: 1).setStroke()
    mark.stroke()
    c.flushGraphics()
    let file = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: directory.appendingPathComponent(file))
  }
}
