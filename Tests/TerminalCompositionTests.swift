import AppKit
import GhosttyTerminal
import Testing

@testable import Saurus

// Drive the system text client callbacks deterministically without switching
// the Mac's active keyboard layout or installing a third-party input method.
@MainActor private final class CompositionView: TerminalInputView {
  var interpret: ((NSEvent) -> Void)?
  override func interpretKeyEvents(_ events: [NSEvent]) {
    for event in events { interpret?(event) }
  }
  func mark(_ text: String) {
    setMarkedText(
      text, selectedRange: NSRange(location: text.utf16.count, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
  }
  func commit(_ text: String) {
    insertText(
      NSAttributedString(string: text), replacementRange: NSRange(location: NSNotFound, length: 0))
  }
}

private final class InputBytes: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()
  func append(_ bytes: Data) { lock.withLock { data.append(bytes) } }
  func read() -> Data { lock.withLock { data } }
}

// Ghostty's text client reads NSApp.currentEvent while interpreting a key.
// Keep this synchronous and restore it before allowing other tests to run.
@MainActor private func terminalKeystroke(
  _ window: NSWindow, _ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags,
  deliver: (NSEvent) -> Void
) throws {
  for type in [NSEvent.EventType.keyDown, .keyUp] {
    let event = try #require(NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: text,
      charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    let saved = NSApp.currentEvent
    NSApp.setValue(event, forKey: "currentEvent")
    defer { NSApp.setValue(saved, forKey: "currentEvent") }
    deliver(event)
  }
}

@Test @MainActor func terminalComposedText() async throws {
  _ = NSApplication.shared
  let view = CompositionView(frame: NSRect(x: 0, y: 0, width: 450, height: 240))
  let bytes = InputBytes()
  let session = InMemoryTerminalSession(write: { bytes.append($0) }, resize: { _ in })
  let controller = TerminalController { $0.withCustom("macos-option-as-alt", "false") }
  let state = TerminalViewState(controller: controller)
  view.controller = controller
  view.terminalState = state
  view.delegate = state
  view.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
  let window = NSWindow(contentRect: view.bounds, styleMask: .titled, backing: .buffered, defer: false)
  window.contentView = view
  defer {
    view.interpret = nil
    withExtendedLifetime(state) { window.contentView = nil }
  }
  try #require(window.makeFirstResponder(view))
  func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = [],
           interpret: @escaping (CompositionView) -> Void) throws {
    view.interpret = { [unowned view] _ in interpret(view) }
    defer { view.interpret = nil }
    try terminalKeystroke(window, code, text, flags) { event in
      if event.type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
    }
  }

  for mode in [0, 5, 8, 31] {
    session.receive("\u{1b}[?2004h\u{1b}[=\(mode)u")
    try #require(session.waitForPendingOutput())
    let start = bytes.read().count
    try key(7, "x") { $0.commit("x") }
    try key(50, "", .option) { $0.mark("\u{60}") }
    #expect(view.hasMarkedText())
    try key(14, "e") { $0.commit("è") }
    #expect(!view.hasMarkedText())
    try key(45, "n") { $0.mark("に") }
    try key(34, "i") { $0.mark("日本語") }
    try key(36, "\r") { $0.commit("日本語") }
    try key(0, "ệ") { $0.commit("ệ") }
    try key(14, "e") { $0.mark("é") }
    try key(53, "\u{1b}") { $0.unmarkText() }
    #expect(!view.hasMarkedText())
    view.mark("🧑")
    view.commit("🧑‍💻")
    view.commit(#" \n \x1b " : "#)
    #expect(!view.hasMarkedText())
    // Direct session writes can pass a key that's still waiting in Ghostty's
    // IO queue. Interleave the two paths without a run loop turn.
    for _ in 0..<32 {
      try key(7, "x") { $0.commit("x") }
      try key(0, "ệ") { $0.commit("ệ") }
    }
    try key(7, "x") { $0.commit("x") }
    #expect(view.paste(text: "test"))
    session.receive("\u{1b}[5n")
    try #require(session.waitForPendingOutput())
    for _ in 0..<150 {
      if bytes.read().dropFirst(start).suffix(4) == Data("\u{1b}[0n".utf8) { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let sent = String(decoding: bytes.read().dropFirst(start), as: UTF8.self)
    let ordinary = mode == 31 ? "\u{1b}[120;;120u\u{1b}[120;1:3u" : mode == 8 ? "\u{1b}[120u" : "x"
    let expected = ordinary + #"è日本語ệ🧑‍💻 \n \x1b " : "# + String(repeating: ordinary + "ệ", count: 32)
      + ordinary + "\u{1b}[200~test\u{1b}[201~\u{1b}[0n"
    #expect(sent == expected, "flags \(mode) sent \(sent.debugDescription)")
  }
}

@Test @MainActor func compositionOwnsShortcutKeys() throws {
  let ws = activityFixture()
  ws.shortcutEdits = []
  ws.local.config = [
    "bindings": [
      "[KeyA]": ["action": "client.sidebar.toggle"],
      "i": ["action": "client.sidebar.toggle"],
      "palette/j": ["action": "client.list.next"],
    ]
  ]
  let view = CompositionView(frame: NSRect(x: 0, y: 0, width: 450, height: 240))
  let window = NSWindow(contentRect: view.bounds, styleMask: .titled, backing: .buffered, defer: false)
  ws.window = window
  window.contentView = view
  defer { window.contentView = nil }
  try #require(window.makeFirstResponder(view))
  view.mark("に")
  #expect(!ws.handle(try activityKey("i", 34)))
  view.unmarkText()
  #expect(!ws.handle(try activityKey("ệ", 0)))
  #expect(ws.sidebar)
  #expect(ws.handle(try activityKey("a", 0)))
  #expect(!ws.sidebar)

  let editor = NSTextView(frame: view.bounds)
  window.contentView = editor
  ws.perform("client.palette.toggle")
  try #require(window.makeFirstResponder(editor))
  editor.setMarkedText(
    "に", selectedRange: NSRange(location: 1, length: 0),
    replacementRange: NSRange(location: NSNotFound, length: 0))
  try #require(editor.hasMarkedText())
  #expect(!ws.handle(try activityKey("j", 38)))
  #expect(!ws.handle(try activityKey("\u{1b}", 53)))
  #expect(ws.listMode == .palette)
  editor.unmarkText()
  #expect(ws.handle(try activityKey("j", 38)))
  #expect(ws.handle(try activityKey("\u{1b}", 53)))
  #expect(ws.listMode == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_COMPOSITION_LAB"] != nil))
@MainActor func desktopComposition() async throws {
  let (ws, host, window) = try desktopInputWindow("SAURUS_COMPOSITION_LAB")
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func wait(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<250 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(label) \(host.status) \(ws.notice)", code: 1)
  }
  try await wait("attach") { host.connected && ws.tab != nil }
  ws.select(host, try #require(ws.tab))
  let pane = try #require(ws.block?.id)
  try await wait("ready") {
    guard let surface = host.surfaces[pane], let view = surface.state.attachedPlatformView else {
      return false
    }
    return window.firstResponder === view && surface.session.readViewportText()?.contains("READY") == true
  }
  let surface = try #require(host.surfaces[pane])
  let view = try #require(surface.state.attachedPlatformView as? AccessibleTerminal)
  let range = NSRange(location: NSNotFound, length: 0)
  let x = try #require(TerminalKeyPress(typing: "x"))
  #expect(view.sendKey(x))
  for (mark, text) in [("`", "è"), ("に", "日本語")] {
    view.setMarkedText(mark, selectedRange: NSRange(location: 1, length: 0), replacementRange: range)
    #expect(view.hasMarkedText())
    view.insertText(text, replacementRange: range)
    #expect(!view.hasMarkedText())
  }
  for type in [NSEvent.EventType.keyDown, .keyUp] {
    let event = try #require(NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: "ệ",
      charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    if type == .keyDown {
      #expect(TerminalInputView.substitutedText(event) == "ệ")
      #expect(!ws.handle(event))
    }
    window.sendEvent(event)
  }
  #expect(view.sendKey(x))
  #expect(view.paste(text: "end"))
  try await wait("delivery") { surface.session.readViewportText()?.contains("DONE") == true }
}
@Test @MainActor func macKeypadEnterAndNavigation() async throws {
  _ = NSApplication.shared
  let view = AccessibleTerminal(frame: NSRect(x: 0, y: 0, width: 450, height: 240))
  let bytes = InputBytes()
  let session = InMemoryTerminalSession(write: { bytes.append($0) }, resize: { _ in })
  view.session = session
  view.controller = TerminalController()
  view.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
  let window = NSWindow(contentRect: view.bounds, styleMask: .titled, backing: .buffered, defer: false)
  window.contentView = view
  defer { window.contentView = nil }
  try #require(window.makeFirstResponder(view))

  // Compare with the same physical presses and releases on a Rex Server PTY.
  let keys: [(UInt16, String, NSEvent.ModifierFlags)] = [
    (76, "\u{3}", [.shift, .numericPad]), (76, "\u{3}", .numericPad),
    (123, "\u{f702}", [.shift, .function, .numericPad]), (126, "\u{f700}", [.function, .numericPad]),
    (125, "\u{f701}", [.control, .function, .numericPad]), (82, "0", .numericPad), (69, "+", .numericPad),
  ]
  let csi = "\u{1b}["
  let arrows = csi + "1;2D" + csi + "A" + csi + "1;5B"
  let cases = [
    (0, "\r\r" + arrows + "0+"),
    (1, csi + "57414;2u" + csi + "57414u" + arrows + "0+"),
    (31, [
      "57414;2u", "57414;2:3u", "57414u", "57414;1:3u",
      "1;2:1D", "1;2:3D", "1;1:1A", "1;1:3A", "1;5:1B", "1;5:3B",
      "57399;;48u", "57399::48;1:3u", "57413;;43u", "57413::43;1:3u",
    ].map { csi + $0 }.joined()),
  ]
  for (mode, expected) in cases {
    session.receive("\(csi)=\(mode)u")
    try #require(session.waitForPendingOutput())
    let start = bytes.read().count
    for (code, text, flags) in keys {
      try terminalKeystroke(window, code, text, flags, deliver: window.sendEvent)
    }
    session.receive(csi + "5n")
    try #require(session.waitForPendingOutput())
    for _ in 0..<150 {
      if bytes.read().dropFirst(start).suffix(4) == Data("\u{1b}[0n".utf8) { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let sent = String(decoding: bytes.read().dropFirst(start), as: UTF8.self)
    #expect(sent == expected + csi + "0n", "flags \(mode) sent \(sent.debugDescription)")
  }
}
