import Combine
import Foundation
import GhosttyTerminal
import SwiftUI

@MainActor
final class AccessibleTerminal: TerminalInputView {
  weak var session: InMemoryTerminalSession?
  var pointerGesture: TerminalPointerGesture?
  var linkPress = false
  var linkMenuPress = false
  let selectionCorners = SelectionCorners()
  override func rightMouseDown(with event: NSEvent) {
    linkMenuPress = handleLink(event, menu: true)
    if !linkMenuPress { super.rightMouseDown(with: event) }
  }
  override func rightMouseUp(with event: NSEvent) {
    if linkMenuPress {
      linkMenuPress = false
      return
    }
    super.rightMouseUp(with: event)
  }
  override func mouseDown(with event: NSEvent) {
    pointerGesture = TerminalPointerGesture(self, event)
    linkPress = handleLink(event, menu: false)
    guard !linkPress else { return }
    super.mouseDown(with: event)
    selectionCorners.update(self)
  }
  override func mouseDragged(with event: NSEvent) {
    guard !linkPress else { return }
    super.mouseDragged(with: event)
    pointerGesture?.drag(self, event)
    selectionCorners.update(self)
  }
  override func mouseUp(with event: NSEvent) {
    defer {
      pointerGesture?.finish(self, event)
      pointerGesture = nil
      linkPress = false
    }
    if linkPress { return }
    super.mouseUp(with: event)
    selectionCorners.update(self)
  }
  private var earlyScroll = InitialScroll()
  func discardEarlyScroll() { earlyScroll = InitialScroll() }
  func deliverEarlyScroll() {
    let events = earlyScroll.take()
    guard window != nil, !isHiddenOrHasHiddenAncestor, let pane = linkSurface,
      pane.output.enabled, pane.state.attachedPlatformView === self, !pane.display.exited
    else { return }
    for event in events { applyScroll(event) }
  }
  override func scrollWheel(with event: NSEvent) {
    if linkSurface?.scroller?.scrollCopy(event) == true { return }
    if let pane = linkSurface, !pane.screenReady {
      if pane.output.enabled { earlyScroll.append(event) }
      return
    }
    applyScroll(event)
  }
  private func applyScroll(_ event: NSEvent) {
    if event.scrollingDeltaY != 0 || event.scrollingDeltaX != 0 {
      if terminalState?.isMouseCaptured == true || linkSurface?.display.alternateScreen == true {
        terminalState?.clearTerminalSelection()
      } else {
        linkSurface?.scroller?.reveal()
      }
    }
    // Ghostty's scroll API carries only deltas. After a tab switch the new
    // surface may never have seen the stationary pointer, so mouse-reporting
    // programs need the event's cell before the first wheel delta.
    if terminalState?.isMouseCaptured == true,
      visibleRect.contains(convert(event.locationInWindow, from: nil))
    {
      super.mouseMoved(with: event)
    }
    super.scrollWheel(with: event)
    linkSurface?.display.sampleAfterOutput()
    selectionCorners.update(self)
  }
  override func selectAll(_ sender: Any?) {
    super.selectAll(sender)
    selectionCorners.update(self)
  }
  // Ghostty starts a new surface focused. AppKit may attach every split
  // after the window's last key notification, without a responder change.
  // Reconcile once per surface, including a rebuild after the first layout.
  private weak var focusSurface: TerminalSurface?
  private func syncInitialFocus() {
    guard let window, let surface = terminalState?.surface, surface !== focusSurface else { return }
    focusSurface = surface
    if window.isKeyWindow && window.firstResponder === self && !isHiddenOrHasHiddenAncestor {
      _ = super.becomeFirstResponder()
    } else {
      _ = super.resignFirstResponder()
    }
  }
  override func layout() {
    super.layout()
    syncInitialFocus()
    linkSurface?.display.sampleAfterOutput()
  }
  override func becomeFirstResponder() -> Bool {
    // A background window can remember its keyboard target. The superclass
    // will focus that target when the window actually becomes key.
    let accepted = window?.isKeyWindow == true ? super.becomeFirstResponder() : acceptsFirstResponder
    if accepted { linkSurface?.display.focusChanged() }
    return accepted
  }
  override func resignFirstResponder() -> Bool {
    let accepted = super.resignFirstResponder()
    if accepted { linkSurface?.display.focusChanged() }
    return accepted
  }
  override func viewDidHide() {
    discardEarlyScroll()
    super.viewDidHide()
    if window?.firstResponder === self { _ = super.resignFirstResponder() }
    focusSurface = nil
    linkSurface?.display.focusChanged()
  }
  override func viewDidUnhide() {
    super.viewDidUnhide()
    focusSurface = nil
    syncInitialFocus()
    linkSurface?.display.focusChanged()
  }
  override func viewDidMoveToWindow() {
    if window == nil { discardEarlyScroll() }
    super.viewDidMoveToWindow()
    focusSurface = nil
    syncInitialFocus()
    linkSurface?.display.moved(to: window)
    // SwiftUI can return a parked view after the selection's focus pass.
    // It already has a grid, so no initial resize will drain held keys.
    if window != nil, let pane = linkSurface, pane.ready { pane.onReattach?() }
    selectionCorners.update(self)
  }
  var pasteAttachment: ((NSPasteboard, Bool) -> Bool)?
  var clipboard: () -> NSPasteboard = { .general }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    if pasteAttachment?(sender.draggingPasteboard, true) == true { return true }
    return super.performDragOperation(sender)
  }
  // Ghostty can consume command-V as a key binding before AppKit dispatches paste(_:).
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.isFunctionChord { return false }
    if event.type == .keyDown, window?.firstResponder === self,
      event.modifierFlags.intersection([.command, .control, .shift, .option]) == .command,
      event.charactersIgnoringModifiers?.lowercased() == "v",
      pasteAttachment?(clipboard(), false) == true
    {
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
  override func paste(_ sender: Any?) {
    if pasteAttachment?(clipboard(), false) != true { super.paste(sender) }
  }
  @IBAction func pasteAsPlainText(_ sender: Any?) {
    super.paste(sender)
  }
  override func copy(_ sender: Any?) {
    shine()
    super.copy(sender)
  }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
  override func accessibilityLabel() -> String? { "Terminal" }
  override func accessibilityValue() -> Any? { session?.readViewportText() }
}
