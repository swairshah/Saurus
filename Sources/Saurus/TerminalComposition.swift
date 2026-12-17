import AppKit
import GhosttyTerminal

extension TerminalViewState {
  // The pinned libghostty has no clear_selection binding. Its preedit
  // path clears a selection on typing, then skips zero-width characters
  // before drawing. Never replace a real input method's marked text.
  @MainActor func clearTerminalSelection() {
    guard surface?.hasSelection() == true, let view = attachedPlatformView,
      !view.hasMarkedText() else { return }
    view.setMarkedText(
      "\u{200B}", selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    view.unmarkText()
  }

  // Keys encoded outside Ghostty's keyDown path still need its local
  // selection and scrollback behavior without sending extra PTY input.
  @MainActor func returnToPrompt() {
    clearTerminalSelection()
    // A scroll may still be on Ghostty's IO queue. Queue the return
    // behind it even when the published scrollbar is already at the end.
    _ = performBindingAction("scroll_to_bottom")
  }
}

extension Surface {
  func sentTerminalKey() {
    state.returnToPrompt()
    display.restartBlink()
  }
}

// Ghostty normally encodes each key using both its hardware position and the
// text returned by interpretKeyEvents. A composition belongs to the input
// method. Its final key (often Return or Space) doesn't describe its text.
@MainActor class TerminalInputView: AppTerminalView {
  weak var terminalState: TerminalViewState?
  weak var linkSurface: Surface?
  private var collectingKeyText = false
  private var inputMethodKeys = Set<UInt16>()

  // Some input utilities replace the Unicode text on a keyboard event
  // without first sending setMarkedText. Compare with this Mac's keyboard
  // layout, not the US position. Let Ghostty translate Option as configured.
  static func substitutedText(_ event: NSEvent) -> String? {
    guard event.type == .keyDown,
      event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      let text = event.characters, text.utf8.count > 1,
      isText(text), text != event.characters(byApplyingModifiers: event.modifierFlags)
    else { return nil }
    return text
  }

  private static func isText(_ text: String) -> Bool {
    !text.isEmpty && text.unicodeScalars.allSatisfy {
      $0.value >= 32 && !(127...159).contains($0.value) && !(0xf700...0xf8ff).contains($0.value)
    }
  }

  // AppKit labels both navigation keys and the keypad with .numericPad.
  // Ghostty treats that bit as Num Lock and adds 128 to the Kitty modifier.
  // Preserve the hardware code, which already identifies every keypad key.
  private func terminalEvent(_ event: NSEvent) -> NSEvent {
    guard event.modifierFlags.contains(.numericPad) else { return event }
    return NSEvent.keyEvent(
      with: event.type, location: event.locationInWindow,
      modifierFlags: event.modifierFlags.subtracting(.numericPad),
      timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
      characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
      isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
  }

  override func keyDown(with event: NSEvent) {
    if !event.isARepeat { inputMethodKeys.remove(event.keyCode) }
    let marked = hasMarkedText()
    if !marked, let text = Self.substitutedText(event) {
      inputMethodKeys.insert(event.keyCode)
      commitText(text)
      return
    }
    let previous = collectingKeyText
    collectingKeyText = !marked
    defer { collectingKeyText = previous }
    super.keyDown(with: terminalEvent(event))
    if marked || hasMarkedText() {
      inputMethodKeys.insert(event.keyCode)
    } else {
      linkSurface?.display.restartBlink()
    }
  }

  override func keyUp(with event: NSEvent) {
    // Avoid an orphan Kitty release for every intermediate keystroke, even
    // if the marked string was committed or cancelled before the key came up.
    if inputMethodKeys.remove(event.keyCode) == nil { super.keyUp(with: terminalEvent(event)) }
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    guard !collectingKeyText,
      let text = (string as? NSAttributedString)?.string ?? string as? String,
      Self.isText(text)
    else {
      super.insertText(string, replacementRange: replacementRange)
      return
    }
    unmarkText()
    commitText(text)
  }

  private func commitText(_ text: String) {
    guard let terminalState, window?.firstResponder === self, !isHiddenOrHasHiddenAncestor else { return }
    terminalState.returnToPrompt()
    linkSurface?.display.restartBlink()
    // Use the same Ghostty IO queue as keyDown. Direct writes to the
    // in-memory session can overtake an earlier key. Escape every byte so
    // backslashes, quotes and spaces are never interpreted as action syntax.
    let literal = text.utf8.map { String(format: "\\x%02x", $0) }.joined()
    _ = terminalState.performBindingAction("text:" + literal)
  }
}
