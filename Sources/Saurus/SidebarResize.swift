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

struct SlidingSidebar: View {
  @ObservedObject var ws: Workspace
  var save: (CGFloat) -> Void = SidebarWidth.save

  var body: some View {
    // Swipe previews clip a full-width sidebar. A divider drag changes the
    // actual width, letting the terminal reflow while the pointer moves.
    Sidebar(ws: ws)
      .frame(width: ws.width)
      .frame(width: ws.sidebarExtent, alignment: ws.sidebarOnRight ? .trailing : .leading)
      .clipped()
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
