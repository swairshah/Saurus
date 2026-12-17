import Combine
import Foundation
import GhosttyTerminal
import SwiftUI

// Keep the first replay and any following live bytes in order until the
// parser has its real grid. Bound a stalled renderer to one public snapshot
// (256 MiB, base64 on the helper pipe) plus a small burst of live output.
struct InitialScreen {
  private(set) var messages = [Object]()
  private var remaining = 344 << 20

  mutating func append(_ message: Object) -> Bool {
    let bytes = message.text("data").utf8.count
    guard messages.count < 4096, bytes <= remaining else { return false }
    remaining -= bytes
    messages.append(message)
    return true
  }
}

@MainActor
final class Surface {
  let output = SurfaceOutput()
  weak var scroller: TerminalScroller?
  let session: InMemoryTerminalSession
  let state: TerminalViewState
  private var measurements: AnyCancellable?
  private var focusChanges: AnyCancellable?
  var reportFocus: ((Bool) -> Void)?
  var onReattach: (() -> Void)?
  let display = TerminalDisplay()
  var selectionBackground: CGColor?
  var pasteAttachment: ((NSPasteboard, Bool) -> Bool)?
  var linkSource: (() -> PreviewSource?)?
  var hoveredLink: String?
  var ready = false
  var initialScreen: InitialScreen?
  var awaiting: DispatchWorkItem?
  // A measured grid can accept keystrokes while the display is connecting.
  // Wheel input first needs Ghostty to know whether to scroll history, emit
  // arrow keys or send mouse reports. The parser runs on a separate queue.
  private(set) var screenReady = false
  private var parsingFirstScreen = false
  func receive(_ bytes: Data, replay: Bool, serverReplies: Bool) {
    display.receive(bytes, replay: replay, serverReplies: serverReplies)
    guard !screenReady, !parsingFirstScreen, replay || !bytes.isEmpty else { return }
    parsingFirstScreen = true
    Task { [weak self, session] in
      let parsed = await Task.detached(priority: .userInitiated) {
        session.waitForPendingOutput()
      }.value
      guard let self else { return }
      self.parsingFirstScreen = false
      self.screenReady = parsed
      if parsed { (self.state.attachedPlatformView as? AccessibleTerminal)?.deliverEarlyScroll() }
    }
  }
  // Ghostty keeps parsing on a detached view and stops its display link.
  // TerminalViewState holds this view weakly, so retain it until SwiftUI
  // asks to display it again. Its delegate and link back to us are weak.
  private var parkedView: AppTerminalView?
  func park() {
    if state.isFocused && output.enabled && display.reportsFocus { reportFocus?(false) }
    parkedView = state.attachedPlatformView
    (parkedView as? AccessibleTerminal)?.pointerGesture = nil
    (parkedView as? AccessibleTerminal)?.discardEarlyScroll()
    hoveredLink = nil
  }
  init(_ id: String, bridge: Bridge, controller: TerminalController, fontSize: Double? = nil) {
    let gate = output
    session = InMemoryTerminalSession(
      write: { [weak bridge] bytes in
        gate.send(bridge, id, bytes)
      },
      resize: { [weak bridge] size in
        gate.resize(bridge, id, size)
      }, suppressesPixelOnlyResizes: false)
    state = TerminalViewState(controller: controller)
    // AppKit can change focus without a layout RPC (window activation or
    // the command palette). Let the server deduplicate it against pane moves.
    focusChanges = state.$isFocused.removeDuplicates().dropFirst().sink { [weak self] focused in
      guard let self, self.output.enabled, self.display.reportsFocus else { return }
      self.reportFocus?(focused)
    }
    measurements = state.$surfaceSize.compactMap { $0 }.sink { [weak bridge] size in
      gate.measure(bridge, id, InMemoryTerminalViewport(
        columns: size.columns, rows: size.rows,
        cellWidthPixels: size.cellWidthPixels, cellHeightPixels: size.cellHeightPixels))
    }
    state.makePlatformView = { [weak self, weak session, weak state] in
      if let view = self?.parkedView {
        self?.parkedView = nil
        return view
      }
      let view = AccessibleTerminal(frame: .zero)
      view.linkSurface = self
      view.session = session
      view.terminalState = state
      view.selectionCorners.background = self?.selectionBackground
      view.pasteAttachment = self?.pasteAttachment
      return view
    }
    state.configuration = TerminalSurfaceOptions(
      backend: .inMemory(session), fontSize: fontSize.map(Float.init), resizeThrottleMilliseconds: 32)
  }
}
