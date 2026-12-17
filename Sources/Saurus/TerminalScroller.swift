import AppKit
import Combine
import GhosttyTerminal
import SwiftUI

// Ghostty's offset is the first visible row, measured from the start of
// scrollback. AppKit's knob ranges from zero to one over the available travel.
struct ScrollRows: Equatable {
  let count, page, top: Int
  var last: Int { count - page }
  var position: Double { last > 0 ? Double(top) / Double(last) : 0 }
  var fraction: CGFloat { count > 0 ? CGFloat(page) / CGFloat(count) : 1 }

  init(count: Int, page: Int, top: Int) {
    self.count = max(0, count)
    self.page = min(self.count, max(1, page))
    self.top = max(0, min(top, self.count - self.page))
  }

  init(_ bar: TerminalScrollbar?) {
    self.init(count: Int(clamping: bar?.total ?? 0), page: Int(clamping: bar?.len ?? 0),
              top: Int(clamping: bar?.offset ?? 0))
  }

  func row(at value: Double) -> Int {
    if !value.isFinite || value <= 0 { return 0 }
    if value >= 1 { return last }
    return Int((Double(last) * value).rounded())
  }
}

struct PaneScrollbar: NSViewRepresentable {
  @ObservedObject var ws: Workspace
  let surface: Surface
  let focused: Bool

  func makeNSView(context: Context) -> TerminalScroller { TerminalScroller() }
  func updateNSView(_ control: TerminalScroller, context: Context) {
    control.connect(surface, workspace: ws, focused: focused)
  }
  static func dismantleNSView(_ control: TerminalScroller, coordinator: ()) {
    control.disconnect()
  }
}

// Preserve AppKit's deltas, pointer location and momentum phases. A long
// outage must not accumulate stale input or an unbounded event history.
struct InitialScroll {
  private var pending: [(ContinuousClock.Instant, NSEvent)] = []

  mutating func append(_ event: NSEvent, now: ContinuousClock.Instant = .now) {
    if pending.count == 128 { pending.removeFirst() }
    pending.append((now, event))
  }

  mutating func take(now: ContinuousClock.Instant = .now) -> [NSEvent] {
    defer { pending = [] }
    return pending.compactMap { time, event in now - time < .seconds(1) ? event : nil }
  }
}

@MainActor
final class TerminalScroller: NSScroller {
  static var width: CGFloat { NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) }

  private weak var surface: Surface?
  private weak var workspace: Workspace?
  private var subscription: AnyCancellable?
  private var copied: ScrollRows?
  private var hideTimer: Timer?
  private var hovering = false
  private var trackingKnob = false
  private var wheelRemainder: CGFloat = 0
  private(set) var rows = ScrollRows(nil)
  private(set) var pinned = false

  init() {
    // Give AppKit a tall initial frame to establish the vertical orientation.
    super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
    // Standalone NSScrollers need their own visibility policy. A wrapping
    // NSScrollView would consume wheel events meant for terminal applications.
    scrollerStyle = .legacy
    target = self
    action = #selector(adjust)
    isContinuous = true
    alphaValue = 0
    setAccessibilityLabel("Terminal history")
    addTrackingArea(NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self))
  }
  required init?(coder: NSCoder) { nil }
  override var isOpaque: Bool { false }
  override var acceptsFirstResponder: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard pinned || alphaValue > 0 else { return nil }
    return super.hitTest(point)
  }

  func connect(_ pane: Surface, workspace ws: Workspace, focused: Bool) {
    let always = ws.scrollerStyle == .legacy
    if surface !== pane || pinned != always {
      disconnect()
      pinned = always
      alphaValue = pinned ? 1 : 0
      surface = pane
      pane.scroller = self
      workspace = ws
      // A burst of output must not invalidate the whole SwiftUI pane or
      // reveal a hidden scroller. Only this control observes the row count.
      subscription = pane.state.$scrollbar.removeDuplicates().sink { [weak self] value in
        guard let self, self.copied == nil else { return }
        let next = ScrollRows(value)
        // Keyboard and scripted scrolling bypass the wheel handler.
        // Resample when leaving or returning to the live cursor.
        if (self.rows.top == self.rows.last) != (next.top == next.last) {
          self.surface?.display.sampleAfterOutput()
        }
        self.reflect(next)
      }
    }
    let mode: NSAppearance.Name = ws.dark ? .darkAqua : .aqua
    if appearance?.name != mode {
      appearance = NSAppearance(named: mode)
      needsDisplay = true
    }
    updateSnapshot(focused ? ws.copyBuffer : nil, pane)
  }

  private func updateSnapshot(_ buffer: CopyBuffer?, _ pane: Surface) {
    let snapshot = buffer.map {
      ScrollRows(count: $0.lines.count, page: $0.page, top: $0.top)
    }
    if copied != snapshot {
      let moved = copied != nil && snapshot != nil && copied?.top != snapshot?.top
      if copied == nil || snapshot == nil { wheelRemainder = 0 }
      copied = snapshot
      reflect(snapshot ?? ScrollRows(pane.state.scrollbar))
      if moved { reveal() }
    }
  }

  func disconnect() {
    hideTimer?.invalidate()
    hideTimer = nil
    hovering = false
    copied = nil
    subscription = nil
    if surface?.scroller === self { surface?.scroller = nil }
    surface = nil
    workspace = nil
  }

  private func reflect(_ value: ScrollRows) {
    rows = value
    isEnabled = rows.last > 0
    knobProportion = rows.fraction
    if !trackingKnob { doubleValue = rows.position }
    if !isEnabled && !pinned { alphaValue = 0 }
  }

  @objc private func adjust() {
    guard isEnabled else { return }
    let row: Int
    switch hitPart {
    case .decrementPage: row = max(0, rows.top - rows.page)
    case .incrementPage: row = min(rows.last, rows.top + rows.page)
    default: row = rows.row(at: doubleValue)
    }
    scroll(to: row)
  }

  private func scroll(to row: Int) {
    guard let surface else { return }
    if let workspace, workspace.surface === surface.state, let buffer = workspace.copyBuffer {
      _ = workspace.copyScroll("client.scroll.lines", ["count": row - buffer.top])
      updateSnapshot(workspace.copyBuffer, surface)
    } else {
      _ = surface.state.scrollToRow(UInt(row))
      surface.display.sampleAfterOutput()
      if let view = surface.state.attachedPlatformView as? AccessibleTerminal {
        view.selectionCorners.update(view)
      }
    }
    reveal()
  }

  override func trackKnob(with event: NSEvent) {
    trackingKnob = true
    super.trackKnob(with: event)
    trackingKnob = false
    reveal()
  }

  func scrollCopy(_ event: NSEvent) -> Bool {
    guard let workspace, let buffer = workspace.copyBuffer, let surface,
      workspace.surface === surface.state else { return false }
    updateSnapshot(buffer, surface)
    let height = CGFloat(surface.state.surfaceSize?.cellHeightPixels ?? 0)
      / (window?.backingScaleFactor ?? 1)
    if event.phase == .began { wheelRemainder = 0 }
    wheelRemainder -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 / max(height, 1) : 3)
    let step = Int(wheelRemainder)
    wheelRemainder -= CGFloat(step)
    if step != 0 { scroll(to: max(0, min(rows.last, rows.top + step))) }
    return true
  }

  override func scrollWheel(with event: NSEvent) {
    surface?.state.attachedPlatformView?.scrollWheel(with: event)
  }

  override func viewWillStartLiveResize() {
    super.viewWillStartLiveResize()
    reveal()
  }
  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    reveal()
  }
  override func mouseEntered(with event: NSEvent) {
    guard alphaValue > 0 else { return }
    hovering = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    guard hovering else { return }
    hovering = false
    needsDisplay = true
    reveal()
  }

  func reveal() {
    guard !pinned, isEnabled else { return }
    alphaValue = 1
    if let timer = hideTimer {
      timer.fireDate = Date(timeIntervalSinceNow: 0.7)
      return
    }
    hideTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.hideTimer = nil
        guard !self.trackingKnob, !self.hovering, !self.inLiveResize, !self.pinned else { return }
        NSAnimationContext.runAnimationGroup { context in
          context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
          self.animator().alphaValue = 0
        }
      }
    }
  }

  override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
    if pinned { super.drawKnobSlot(in: slotRect, highlight: flag) }
  }
  override func drawKnob() {
    if pinned { return super.drawKnob() }
    let knob = rect(for: .knob)
    let width: CGFloat = hovering || trackingKnob ? 10 : 6
    let rect = NSRect(x: bounds.maxX - width - 3, y: knob.minY, width: width, height: knob.height)
    let path = NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2)
    NSColor.labelColor.withAlphaComponent(0.48).setFill()
    path.fill()
    NSColor.windowBackgroundColor.withAlphaComponent(0.6).setStroke()
    path.stroke()
  }
}
