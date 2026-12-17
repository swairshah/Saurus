import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct PairCode: View {
  let link: String
  @Environment(\.displayScale) private var scale
  private static let context = CIContext(options: [.cacheIntermediates: false])
  static let points = 230

  // Render at an integer number of backing pixels per module. Keep the three
  // finder patterns intact and at least four white modules on each side.
  static func image(_ link: String, scale: Int) -> CGImage? {
    guard !link.isEmpty, link.utf8.count <= 1200, (1...4).contains(scale) else { return nil }
    let generator = CIFilter.qrCodeGenerator()
    generator.message = Data(link.utf8)
    generator.correctionLevel = "H"
    guard let grid = generator.outputImage else { return nil }
    let n = Int(grid.extent.width)
    guard n > 20, n <= 180 else { return nil }
    var modules = [UInt8](repeating: 255, count: n * n)
    context.render(
      grid, toBitmap: &modules, rowBytes: n, bounds: grid.extent, format: .L8, colorSpace: nil)
    let width = points * scale
    let step = width / (n + 8)
    let offset = (width - n * step) / 2
    guard step >= 1,
      let draw = CGContext(
        data: nil, width: width, height: width,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    draw.setFillColor(gray: 1, alpha: 1)
    draw.fill(CGRect(x: 0, y: 0, width: width, height: width))
    draw.translateBy(x: CGFloat(offset), y: CGFloat(offset))
    draw.scaleBy(x: CGFloat(step), y: CGFloat(step))
    draw.setFillColor(gray: 0, alpha: 1)
    let styled = step >= 4
    for y in 0..<n {
      for x in 0..<n where modules[y * n + x] < 128 {
        let cell = CGRect(x: x, y: y, width: 1, height: 1)
        let finder = (x < 9 && (y < 9 || y >= n - 9)) || (x >= n - 9 && y >= n - 9)
        if styled && !finder { draw.fillEllipse(in: cell) } else { draw.fill(cell) }
      }
    }
    if styled && n >= 31 {
      let side = CGFloat(min(n / 6, 9))
      let left = (CGFloat(n) - side) / 2
      let rect = CGRect(x: left, y: left, width: side, height: side)
      draw.setFillColor(gray: 1, alpha: 1)
      draw.fill(rect.insetBy(dx: -0.5, dy: -0.5))
      draw.setFillColor(red: 0.05, green: 0.16, blue: 0.17, alpha: 1)
      draw.addPath(
        CGPath(roundedRect: rect, cornerWidth: side / 4, cornerHeight: side / 4, transform: nil))
      draw.fillPath()
      draw.translateBy(x: left, y: left)
      draw.scaleBy(x: side / 10, y: side / 10)
      draw.setStrokeColor(gray: 1, alpha: 1)
      draw.setLineWidth(1.1)
      draw.setLineJoin(.round)
      draw.setLineCap(.round)
      draw.move(to: CGPoint(x: 2.4, y: 7))
      draw.addLine(to: CGPoint(x: 4.6, y: 5))
      draw.addLine(to: CGPoint(x: 2.4, y: 3))
      draw.move(to: CGPoint(x: 5.1, y: 3))
      draw.addLine(to: CGPoint(x: 7.5, y: 3))
      draw.strokePath()
    }
    return draw.makeImage()
  }

  var body: some View {
    let backing = max(1, Int(scale.rounded()))
    if let image = Self.image(link, scale: backing) {
      Image(decorative: image, scale: CGFloat(backing)).interpolation(.none)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel(
          link.hasPrefix("https://") ? "Server address QR code" : "Saurus pairing code")
    } else {
      Text("QR code unavailable. Copy the link instead.").foregroundStyle(.secondary)
    }
  }
}
