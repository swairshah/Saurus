import AppKit
import GhosttyTerminal
import SwiftUI

struct PanePadding: Equatable {
  static let range = 0...48

  static func clamped(_ value: String) -> Int {
    min(range.upperBound, max(range.lowerBound, Int(value) ?? 0))
  }

  let horizontal, top, bottom: Int
  let color: String
  // libghostty only recomputes live insets in balanced mode. Give the
  // renderer an extra cell so we can align its centered grid to the leading
  // edge and still paint the opposite margin, even with asymmetric insets.
  let extraX, extraY: Int
  var nativeX: Int { horizontal + extraX }
  var nativeY: Int { max(top, bottom) + extraY }
  var overhang: CGSize {
    CGSize(width: extraX * 2, height: nativeY * 2 - top - bottom)
  }

  func layout(_ grid: TerminalGridMetrics?, scale: CGFloat, bottomAnchor: Bool) -> PaneGrid {
    let frame = grid?.centeredFrame(scale: scale)
    let origin = frame?.origin ?? CGPoint(x: nativeX, y: nativeY)
    // While a live settings change is in flight the last measurement can
    // still describe the old surface. Never shift text by more than one row.
    let slack: CGFloat
    if let grid, let frame {
      let extra = CGFloat(grid.heightPixels) / scale - frame.height - CGFloat(2 * nativeY)
      slack = max(0, min(extra, CGFloat(grid.cellHeightPixels) / scale))
    } else {
      slack = 0
    }
    let x = CGFloat(horizontal)
    let y = CGFloat(top) + (bottomAnchor ? slack : 0)
    let left = x - origin.x
    let above = y - origin.y
    return PaneGrid(
      insets: EdgeInsets(
        top: above, leading: left, bottom: -overhang.height - above,
        trailing: -overhang.width - left),
      clip: color == "background"
        ? frame.map { CGRect(origin: CGPoint(x: x, y: y), size: $0.size) } : nil,
      slack: slack)
  }
}

struct PaneGrid: Shape {
  let insets: EdgeInsets
  let clip: CGRect?
  let slack: CGFloat

  func path(in rect: CGRect) -> Path {
    // The pinned renderer keeps the old edge flags after switching from
    // extend to background. Expose the pane background outside the cells.
    Path(clip.map { $0.intersection(rect) } ?? rect)
  }
}

extension TerminalGridMetrics {
  func centeredFrame(scale: CGFloat) -> CGRect {
    let w = CGFloat(columns) * CGFloat(cellWidthPixels)
    let h = CGFloat(rows) * CGFloat(cellHeightPixels)
    return CGRect(
      x: floor(max(0, CGFloat(widthPixels) - w) / 2) / scale,
      y: floor(max(0, CGFloat(heightPixels) - h) / 2) / scale,
      width: w / scale, height: h / scale)
  }
}

extension Workspace {
  var panePadding: PanePadding {
    let vertical = Int(metric("interface.pane_padding.vertical"))
    let color =
      switch option("interface.pane_padding.color") {
      case "off": "background"
      case "always": "extend-always"
      default: "extend"
      }
    return PanePadding(
      horizontal: Int(metric("interface.pane_padding.horizontal")), top: headers ? 2 : vertical,
      bottom: vertical, color: color, extraX: Int(ceil(size / 2)), extraY: Int(ceil(size)))
  }
}
