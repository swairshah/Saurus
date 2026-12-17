import AppKit
import SwiftUI

enum SidebarWidth {
  static let limits: ClosedRange<CGFloat> = 167...480

  static func initial(in defaults: UserDefaults) -> CGFloat {
    guard defaults.object(forKey: "sidebarWidth") != nil else { return 240 }
    return clamp(defaults.double(forKey: "sidebarWidth"))
  }

  static func clamp(_ width: CGFloat) -> CGFloat {
    min(limits.upperBound, max(limits.lowerBound, width))
  }

  static func save(_ width: CGFloat) {
    UserDefaults.standard.set(width, forKey: "sidebarWidth")
  }
}

struct SidebarWindowFrame {
  let frame: CGRect
  let bounds: CGRect
  let minimumWidth: CGFloat
  let right: Bool

  func resized(by change: CGFloat) -> CGRect {
    let target = min(bounds.width, max(minimumWidth, frame.width + change))
    // Hold the edge beside the sidebar fixed, moving the other edge.
    let x = right ? frame.maxX - target : frame.minX
    return CGRect(x: min(bounds.maxX - target, max(bounds.minX, x)), y: frame.minY,
                  width: target, height: frame.height)
  }
}

extension Workspace {
  var paneMargin: CGFloat { compactPanes ? 0 : 8 }
  var sidebarLayoutWidth: CGFloat { sidebar ? width : 0 }

  var sidebarWindowFrame: SidebarWindowFrame? {
    guard !enabled("interface.window.window_width"), let window,
      !window.styleMask.contains(.fullScreen), let screen = window.screen
    else { return nil }
    return SidebarWindowFrame(frame: window.frame, bounds: screen.visibleFrame,
                              minimumWidth: max(650, window.minSize.width), right: sidebarOnRight)
  }
}

struct SlidingSidebar: View {
  @ObservedObject var ws: Workspace
  var save: (CGFloat) -> Void = SidebarWidth.save

  var body: some View {
    // Swipe previews clip a full-width sidebar. A divider drag changes the
    // actual width, letting the terminal reflow while the pointer moves.
    Sidebar(ws: ws)
      .frame(width: ws.width)
      .background {
        // When closing or peeking, the terminal already occupies this space.
        // Keep tab labels legible until the reveal is fully clipped.
        if !ws.sidebar { ws.compactPanes ? ws.background : ws.tabStrip }
      }
      .frame(width: ws.sidebarExtent, alignment: ws.sidebarOnRight ? .trailing : .leading)
      .clipped()
      // Animate the reveal inside a fixed slot. A terminal must receive only
      // the final grid, even when the swipe pauses or reverses direction.
      .animation(ws.layoutAnimation, value: ws.sidebar)
      .frame(width: ws.sidebarLayoutWidth, alignment: ws.sidebarOnRight ? .trailing : .leading)
      .contentShape(Rectangle())
      .overlay(alignment: ws.sidebarOnRight ? .leading : .trailing) {
        if ws.sidebar && ws.sidebarPreview == nil {
          SidebarDivider(ws: ws, save: save)
            .frame(width: 10)
            .offset(x: ws.sidebarOnRight ? -5 : 5)
        }
      }
      .allowsHitTesting(ws.sidebar && ws.sidebarPreview == nil)
      .accessibilityHidden(!ws.sidebar)
      .zIndex(1)
  }
}

struct SidebarDivider: NSViewRepresentable {
  let ws: Workspace
  var save: (CGFloat) -> Void

  func makeNSView(context: Context) -> Grip { Grip() }
  func updateNSView(_ view: Grip, context: Context) {
    view.ws = ws
    view.save = save
  }

  final class Grip: NSView {
    weak var ws: Workspace?
    var save: ((CGFloat) -> Void)?
    private var start: (x: CGFloat, width: CGFloat, right: Bool)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
      addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
      guard let ws, ws.sidebar, ws.sidebarPreview == nil else { return }
      start = (event.locationInWindow.x, ws.width, ws.sidebarOnRight)
      NSCursor.resizeLeftRight.set()
    }

    override func mouseDragged(with event: NSEvent) {
      guard let ws, let start, ws.sidebar, start.right == ws.sidebarOnRight else { return }
      // Local coordinates move with the divider and would cancel out part
      // of the following drag. Measure every event from the original press.
      let delta = event.locationInWindow.x - start.x
      let width = SidebarWidth.clamp(start.width + (start.right ? -delta : delta))
      if width != ws.width { ws.width = width }
      NSCursor.resizeLeftRight.set()
    }

    override func mouseUp(with event: NSEvent) {
      defer {
        start = nil
        window?.invalidateCursorRects(for: self)
      }
      guard let ws, let start, ws.sidebar, start.right == ws.sidebarOnRight else { return }
      mouseDragged(with: event)
      if ws.width != start.width { save?(ws.width) }
    }
  }
}
