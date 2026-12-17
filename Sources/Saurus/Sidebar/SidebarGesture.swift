import AppKit
import SwiftUI

// A two-finger trackpad swipe arrives as phased, precise scrolls. Decide on an
// axis once per touch, and never let the momentum tail start a second gesture.
struct SidebarGesture {
  enum Result: Equatable {
    case pass, consume
    case show(Bool)
  }

  private enum Axis { case pending, vertical, horizontal, finished }
  private var axis = Axis.pending
  private var x: CGFloat = 0
  private var y: CGFloat = 0
  var horizontalDelta: CGFloat? { axis == .horizontal ? x : nil }

  mutating func scroll(
    dx: CGFloat, dy: CGFloat, natural: Bool, phase: NSEvent.Phase,
    momentum: NSEvent.Phase, right: Bool
  ) -> Result {
    if !momentum.isEmpty {
      return axis == .horizontal || axis == .finished ? .consume : .pass
    }
    if phase.contains(.mayBegin) || phase.contains(.began) { self = Self() }
    if phase.isEmpty || phase.contains(.mayBegin) { return .pass }
    if phase.contains(.cancelled) || phase.contains(.ended) {
      if axis == .horizontal { axis = .finished }
      return axis == .finished ? .consume : .pass
    }
    guard axis != .vertical else { return .pass }
    guard axis != .finished else { return .consume }
    x += natural ? dx : -dx
    y += dy
    if axis == .pending {
      guard max(abs(x), abs(y)) >= 6 else { return .pass }
      guard abs(x) > abs(y) * 1.6 else {
        axis = .vertical
        return .pass
      }
      axis = .horizontal
    }
    guard abs(x) >= 42 else { return .consume }
    axis = .finished
    return .show((x > 0) != right)
  }
}

extension Workspace {
  func resetSidebarPreview() {
    if sidebarPreview != nil { withAnimation(layoutAnimation) { sidebarPreview = nil } }
  }
  func handleSidebarGesture(_ event: NSEvent) -> Bool {
    let gesture = option("interface.window.sidebar_swipe")
    guard !isQuick, !canvas, palette == nil, !horizontal, window?.attachedSheet == nil,
      enabled("interface.keyboard_trackpad.use_gestures"),
      gesture == "swipe" || gesture == "option_swipe" && event.modifierFlags.contains(.option),
      event.modifierFlags.intersection([.control, .command, .shift]).isEmpty
    else {
      sidebarGesture = SidebarGesture()
      resetSidebarPreview()
      return false
    }
    if event.type == .swipe {
      guard abs(event.deltaX) > abs(event.deltaY) else { return false }
      showSidebar((event.deltaX < 0) != sidebarOnRight)
      return true
    }
    guard event.type == .scrollWheel, event.hasPreciseScrollingDeltas else { return false }
    switch sidebarGesture.scroll(
      dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
      natural: event.isDirectionInvertedFromDevice,
      phase: event.phase, momentum: event.momentumPhase, right: sidebarOnRight)
    {
    case .pass:
      resetSidebarPreview()
      return false
    case .consume:
      if let delta = sidebarGesture.horizontalDelta, event.momentumPhase.isEmpty,
        layoutAnimation != nil
      {
        let projected = (sidebar ? width : 0) + (sidebarOnRight ? -delta : delta)
        sidebarPreview = min(width, max(0, projected))
      } else {
        resetSidebarPreview()
      }
      return true
    case .show(let visible):
      showSidebar(visible)
      return true
    }
  }
}
