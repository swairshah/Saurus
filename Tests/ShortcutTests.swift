import AppKit
import SwiftUI
import Testing

@testable import Saurus

private func bind(_ keys: [String], _ action: String, mode: String = "", remove: Bool = false)
  -> Object
{
  ["op": remove ? "remove" : "bind", "keys": keys, "action": action, "mode": mode]
}

@Test func shortcutLayersAndPrefixes() {
  let root = ShortcutSequence()
  let steps = [
    bind(["cmd+k"], "a"), bind(["cmd+k", "x"], "b"), bind(["cmd+k", "x", "y"], "c"),
    bind(["ctrl+e", "p"], "d"), bind(["ctrl+e"], "e"),
    bind(["ctrl+f", "p"], "f"), bind(["ctrl+f"], "g"), bind(["ctrl+f"], "", remove: true),
    bind(["cmd+w"], "pane.close", remove: true), bind(["ctrl+tab"], "bogus", remove: true),
    bind(["f1"], "old"), bind(["f1"], "new"), bind(["f1"], "new", remove: true),
  ]
  let map = ShortcutBindings(config: ["key_steps": steps], overrides: [:])
  #expect(map.shortcuts["a"] == nil)
  #expect(map.shortcuts["session.switch"] == "")
  #expect(map.shortcuts["b"] == nil)
  #expect(map.shortcuts["c"] == "cmd+k>x>y")
  #expect(map.shortcuts["d"] == nil)
  #expect(map.shortcuts["e"] == "ctrl+e")
  #expect(map.shortcuts["f"] == "ctrl+f>p")
  #expect(map.shortcuts["old"] == "f1")
  #expect(map.shortcuts["pane.close"] == "")
  func check(_ key: String, _ prefix: [String] = []) -> ShortcutBindings.Match {
    map.resolve(key, physical: "", modes: [], sequence: ShortcutSequence(keys: prefix))
  }
  guard case .prefix(let path) = check("cmd+k"),
    case .prefix = check("x", ["cmd+k"]),
    case .run(let winner, _) = check("y", ["cmd+k", "x"]),
    case .run = check("ctrl+e"), case .prefix = check("ctrl+f"),
    case .pass = check("ctrl+tab"), case .unbound = check("cmd+w"),
    case .cancel = check("escape", ["cmd+k"]), case .cancel = check("q", ["cmd+k"])
  else {
    Issue.record("Incorrect path or removal")
    return
  }
  #expect(winner.action == "c")
  #expect(path.keys == ["cmd+k"])
  let custom = ShortcutBindings(
    config: ["key_steps": steps], overrides: ["client.tab.new": "cmd+k"])
  guard case .run(let result, _) = custom.resolve("cmd+k", physical: "", modes: [], sequence: root)
  else {
    Issue.record("In-app assignment failed to mask the prefix")
    return
  }
  #expect(result.action == "client.tab.new")
  #expect(custom.shortcuts["client.tab.new"] == "cmd+k")
  #expect(custom.shortcuts["c"] == nil)
}

@Test func shortcutModesAndHardware() {
  let root = ShortcutSequence()
  let steps = [
    bind(["a"], "root"), bind(["a"], "lower", mode: "lower"), bind(["x"], "nested", mode: "upper"),
    bind(["esc"], "custom", mode: "upper"), bind(["b"], "", mode: "upper", remove: true),
    bind(["ctrl+[KeyY]"], "position"), bind(["ctrl+x"], "character"),
    bind(["shift+5"], "percent"), bind(["shift+[Digit5]"], "number"),
  ]
  let config: Object = ["key_steps": steps, "modes": ["closed": ["exclusive": true]]]
  let map = ShortcutBindings(config: config, overrides: [:])
  func check(_ key: String, _ stack: [String], _ hardware: String = "") -> ShortcutBindings.Match {
    map.resolve(key, physical: hardware, modes: stack.map { ($0, false) }, sequence: root)
  }
  let stack = ["lower", "upper"]
  let position = ForwardedKey.physical(16, flags: .control)
  let character = ForwardedKey.logical(16, base: "x", flags: .control)
  #expect(position == "ctrl+[KeyY]")
  #expect(character == "ctrl+x")
  #expect(ForwardedKey.physical(123, flags: .option) == "alt+[ArrowLeft]")
  #expect(ForwardedKey.logical(23, base: "5", flags: .shift) == "shift+5")
  #expect(ForwardedKey.logical(111, base: "", flags: []) == "f12")
  guard case .run(let nested, _) = check("a", stack), case .blocked = check("b", stack),
    case .run(let escape, _) = check("escape", stack), case .leave = check("escape", ["lower"]),
    case .blocked = check("a", stack + ["closed"]),
    case .run(let layout, _) = check(character, stack, position),
    case .run(let hardware, _) = check("shift+5", [], "shift+[Digit5]")
  else {
    Issue.record("Mode fallback or physical key resolution failed")
    return
  }
  #expect(
    [nested.action, escape.action, layout.action, hardware.action] == [
      "lower", "custom", "character", "number",
    ])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_KEY_LAB"] == "1"))
@MainActor func desktopKeyCallbacks() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  ws.shortcutOverrides = [:]
  ws.horizontal = false
  ws.sidebar = true
  ws.start()
  defer { ws.stop() }
  let h = ws.local
  func waitFor(_ description: String, _ test: () -> Bool) async throws {
    for _ in 0..<150 {
      if test() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(
      domain: "\(description) \(ws.notice) \(h.status) \(h.configError) \(ws.block?.label ?? "-")",
      code: 1)
  }
  func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 2, windowNumber: 0,
        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: code))
    #expect(ws.handle(event))
  }
  try await waitFor("load") {
    h.connected && ws.block != nil && !h.config.rows("key_steps").isEmpty
  }
  let publicServer = env["SAURUS_KEY_PUBLIC"] == "1"
  #expect(h.usesPublicBridge == publicServer)
  if !publicServer {
    try await waitFor("server.version") { ws.serverVersion.running?.api?.upperBound == 41 }
    ws.perform("client.pair_device")
    #expect(ws.showingPairDevice)
    ws.serverSettings.refresh(h)
    try await waitFor("local pairing status") {
      PairingStep(connected: h.connected, status: ws.serverSettings.status) == .disabled
    }
    #expect(ws.serverSettings.status.object("pairing").text("state") == "off")
    ws.showingPairDevice = false
  }
  #expect(h.configError == "")
  ws.perform("session.switch")
  try press("j", 38)
  #expect(ws.paletteStep == 1)
  ws.dismiss()
  ws.perform("client.palette.toggle")
  try press("j", 38)
  #expect(ws.paletteStep == 0)
  ws.dismiss()
  let horizontal = ws.horizontal
  ws.horizontal = true
  ws.showActivity()
  try press("g", 5)
  #expect(ws.sequence.qualified == "activity/g")
  try press("j", 38)
  #expect(ws.activityPopup != nil && ws.sequence.isEmpty && ws.paletteStep == 0)
  ws.dismissActivityPopup()
  ws.horizontal = horizontal
  ws.copyBuffer = CopyBuffer("abcd\nsecond")
  try press("g", 5)
  try press("g", 5)
  try press("z", 6)
  #expect(ws.copyBuffer?.selected == "ab")
  try press("h", 4)
  #expect(ws.copyBuffer?.cursor.col == 1)
  try press("x", 7)
  #expect(ws.copyBuffer?.cursor == .init(row: 0, col: 0))
  try press("q", 12)
  #expect(ws.copyBuffer == nil)
  try press("k", 40, .control)
  #expect(ws.sequence.keys == ["ctrl+[KeyK]"])
  // Allow enough time to read the available choices, then explicitly
  // request help with automatic hints off. Neither pause can consume a key.
  try await Task.sleep(for: .milliseconds(1750))
  #expect(ws.sequence.keys == ["ctrl+[KeyK]"])
  let hints = ws.shortcuts.hints(in: ws.sequence, actions: [:])
  #expect(hints.map { $0.0 } == ["b", "g", "n", "p"])
  ws.prefs["terminal.keyboard.sequence_hints"] = "false"
  #expect(!ws.showsKeyHints)
  try press("h", 4)
  #expect(ws.showsKeyHints && ws.explicitHints && ws.palette == nil)
  try await Task.sleep(for: .milliseconds(8250))
  try #require(ws.showsKeyHints && ws.sequence.keys == ["ctrl+[KeyK]"])
  try press("b", 11)
  #expect(ws.sequence.isEmpty && !ws.explicitHints)
  try await waitFor("callback") { ws.block?.label == "Sequence received" }
  try press("j", 38, .control)
  try await waitFor("single") { ws.block?.label == "Single received" }
  try press("w", 13, .control)
  try press("z", 6)
  let repeated = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 3, windowNumber: 0,
      context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: true, keyCode: 6))
  let released = try #require(
    NSEvent.keyEvent(
      with: .keyUp, location: .zero, modifierFlags: [], timestamp: 4, windowNumber: 0, context: nil,
      characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
  #expect(ws.handle(repeated))
  #expect(ws.releaseForwardedKey(released))
  #expect(!ws.releaseForwardedKey(released))
  let original = ws.block?.id
  #expect(MenuSnapshot(ws).shortcut("client.tab.new") == nil)
  try press("t", 17, .command)
  let tabUp = try #require(NSEvent.keyEvent(
    with: .keyUp, location: .zero, modifierFlags: .command, timestamp: 5, windowNumber: 0,
    context: nil, characters: "t", charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
  #expect(ws.releaseForwardedKey(tabUp))
  #expect(!ws.releaseForwardedKey(tabUp))
  #expect(ws.block?.id == original)
  try press("r", 15, .control)
  try press("i", 34)
  #expect(ws.modes.map { $0.0 } == ["outer", "inner"])
  try press("s", 1)
  #expect(ws.sidebar)
  try press("\u{1b}", 53)
  #expect(ws.modes.count == 2 && ws.activity)
  try press("a", 0)
  #expect(ws.sequence.mode == "outer")
  try press("b", 11)
  #expect(!ws.sidebar)
  try press("x", 7)
  try press("\u{1b}", 53)
  #expect(ws.modes.isEmpty)
  try press("u", 32, .control)
  try press("e", 14, .control)
  #expect(!ws.sidebar)
  try press("z", 6)
  try press("o", 31, .control)
  try press("a", 0)
  try press("b", 11)
  #expect(ws.modes.isEmpty && ws.sidebar)
  try press("e", 14, .control)
  #expect(!ws.sidebar && ws.sequence.isEmpty)
  try press("\u{f707}", 118)
  #expect(ws.sidebar)
  try press("k", 40, .command)
  try press("\u{1b}", 53)
  #expect(ws.sequence.isEmpty && ws.palette == nil)
  let config = URL(fileURLWithPath: try #require(env["SAURUS_CONFIG"]))
  try press("k", 40, .control)
  try "rex.bind('ctrl+[KeyK]','client.sidebar.toggle')".write(
    to: config, atomically: true, encoding: .utf8)
  ws.perform("config.reload")
  try await waitFor("reload") { h.config.rows("key_steps").count == 1 && ws.sequence.isEmpty }
  try press("k", 40, .control)
  #expect(!ws.sidebar)
  // An independent CLI can reload the primary server while the window
  // stays connected. The old binding must be replaced on this connection.
  let generation = h.connectionGeneration
  let revision = h.config.text("key_revision")
  try "rex.bind('cmd+p>e','client.sidebar.toggle')".write(
    to: config, atomically: true, encoding: .utf8)
  let socket = try #require(env["SAURUS_SOCKET"])
  try #require(socket.hasPrefix("/tmp/saurus-compare."))
  let reload = Process()
  reload.executableURL = helper
  reload.arguments = ["-S", socket, "--autostart=false", "config", "reload"]
  try reload.run()
  try await waitFor("external reload") {
    !reload.isRunning && h.config.text("key_revision") != revision
  }
  #expect(reload.terminationStatus == 0 && h.connectionGeneration == generation)
  try press("p", 35, .command)
  #expect(ws.sequence.keys == ["cmd+p"])
  try press("e", 14)
  #expect(ws.sidebar && ws.sequence.isEmpty)
}

@Test @MainActor func keyHintNavigation() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = ["terminal.keyboard.sequence_hints": "false"]
  ws.horizontal = false
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.local.config = [
    "key_steps": [
      bind(["b", "h"], "client.key_hints.show", mode: "tools"),
      bind(["b", "g", "g"], "client.sidebar.toggle", mode: "tools"),
    ]
  ]
  ws.modes = [("tools", true)]
  func press(_ text: String, _ code: UInt16, repeatKey: Bool = false) throws {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2, windowNumber: 0,
      context: nil, characters: text, charactersIgnoringModifiers: text,
      isARepeat: repeatKey, keyCode: code))
    #expect(ws.handle(event))
  }
  let original = ws.sidebar
  try press("b", 11)
  #expect(!ws.showsKeyHints && ws.sequence.qualified == "tools/b")
  try press("h", 4)
  try press("h", 4, repeatKey: true)
  #expect(ws.showsKeyHints && ws.sequence.qualified == "tools/b")
  try press("g", 5)
  #expect(ws.showsKeyHints && ws.sequence.qualified == "tools/b>g")
  try press("\u{1b}", 53)
  #expect(!ws.showsKeyHints && ws.sequence.isEmpty && ws.modes.count == 1)
  try press("b", 11)
  #expect(!ws.showsKeyHints)
  ws.perform("client.key_hints.show")
  #expect(ws.showsKeyHints)
  try press("g", 5)
  try press("g", 5)
  #expect(ws.modes.isEmpty && ws.sequence.isEmpty && !ws.explicitHints)
  #expect(ws.sidebar != original)
}

extension WorkspaceInteractionTests {
  @Test @MainActor func scrollThroughKeyHints() async throws {
    _ = NSApplication.shared
    let ws = Workspace()
    ws.shortcutOverrides = [:]
    ws.shortcutEdits = []
    ws.prefs = ["terminal.keyboard.sequence_hints": "true"]
    let keys = Array("abcdefghijklmnopqrstuvwxyz").map(String.init)
    let actions = Dictionary(uniqueKeysWithValues: keys.map { ("tool." + $0, ["title": "Open " + $0.uppercased()]) })
    ws.local.config = [
      "key_steps": keys.map { bind(["cmd+p", $0], "tool." + $0) },
      "actions": actions,
    ]
    ws.notice = "Previous command"
    ws.sequence = ShortcutSequence(keys: ["cmd+p"])
    let frame = CGRect(x: 0, y: 0, width: 300, height: 155)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    let view = NSHostingView(rootView: ShortcutOverlay(ws: ws)
      .frame(width: frame.width, height: frame.height)
      .background(Color(nsColor: .windowBackgroundColor)))
    ws.window = window
    ws.installEventMonitor()
    window.contentView = view
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.orderBack(nil)
    defer {
      ws.stop()
      window.orderOut(nil)
    }
    func scroller(_ view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView { return scroll }
      return view.subviews.compactMap(scroller).first
    }
    try await Task.sleep(for: .milliseconds(180))
    view.layoutSubtreeIfNeeded()
    let card = try #require(ws.keyHintsCard.view)
    #expect(card.convert(card.bounds, to: nil).minX == 20)
    #expect(card.bounds.height <= frame.height - 32)
    let scroll = try #require(scroller(view))
    let document = try #require(scroll.documentView)
    #expect(document.bounds.height >= CGFloat(keys.count * 19))
    #expect(scroll.documentVisibleRect.minY == 0)
    scroll.contentView.scroll(to: CGPoint(
      x: 0, y: document.bounds.height - scroll.documentVisibleRect.height))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await Task.sleep(for: .milliseconds(150))
    #expect(abs(scroll.documentVisibleRect.maxY - document.bounds.maxY) < 1)
    #expect(ws.showsKeyHints)
    if let file = ProcessInfo.processInfo.environment["SAURUS_SHORTCUT_RENDER"] {
      let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: image)
      try image.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: file + ".last.png"))
    }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: 64), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    #expect(ws.keyHintsCard.contains(try mouse(.leftMouseDown, 140)))
    for x: CGFloat in [110, 12] {
      let click = try mouse(.leftMouseDown, x)
      #expect(ws.keyHintsCard.contains(click) == (x == 110))
      #expect(click.window === window && ws.window === window)
      NSApp.sendEvent(click)
      NSApp.sendEvent(try mouse(.leftMouseUp, x))
      try await Task.sleep(for: .milliseconds(70))
      #expect(ws.showsKeyHints == (x == 110))
    }
    #expect(ws.sequence.isEmpty && !ws.showsKeyHints)
  }
}

@Test @MainActor func keyHintAppearance() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.shortcutOverrides = [:]
  ws.local.config = [
    "key_steps": [
      bind(["ctrl+b", "n"], "client.tab.next"),
      bind(["ctrl+b", "p"], "client.tab.previous"),
      bind(["ctrl+b", "s"], "pane.split"),
      bind(["ctrl+b", "g", "g"], "client.scroll.top"),
      bind(["ctrl+b", "h"], "client.key_hints.show"),
      bind(["ctrl+b", "shift+5"], "pane.split.right"),
    ]
  ]
  ws.sequence = ShortcutSequence(keys: ["ctrl+b"])
  ws.explicitHints = true
  let choices = ws.shortcuts.hints(in: ws.sequence, actions: [:])
  #expect(
    choices.map { $0.1 } == [
      "More…", "Show Next Tab", "Show Previous Tab", "Split Pane", "Split Pane Right",
    ])
  let layout = HStack(spacing: 0) {
    ShortcutOverlay(ws: ws).frame(width: 296, height: 240)
      .background(Color(white: 0.95)).environment(\.colorScheme, .light)
    ShortcutOverlay(ws: ws).frame(width: 296, height: 240)
      .background(Color(white: 0.09)).environment(\.colorScheme, .dark)
  }
  let view = NSHostingView(rootView: layout)
  view.frame = CGRect(x: 0, y: 0, width: 592, height: 240)
  view.layoutSubtreeIfNeeded()
  #expect(view.fittingSize == CGSize(width: 592, height: 240))
  let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
  view.cacheDisplay(in: view.bounds, to: image)
  if let path = ProcessInfo.processInfo.environment["SAURUS_SHORTCUT_RENDER"] {
    let data = try #require(image.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: path))
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REXD_LAB"] == "1"))
@MainActor func desktopRexStack() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let home = URL(fileURLWithPath: try #require(env["SAURUS_REXD_TEST_HOME"]))
  let original = try #require(env["SAURUS_REXD_TEST_BLOCK"])
  let leader = env["SAURUS_REXD_LEADER"] == "cmd+p"
  let ws = Workspace(helperURL: helper)
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.prefs = [:]
  ws.start()
  defer { ws.stop() }
  let host = ws.local
  func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<320 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "\(label) \(host.status) \(host.configError) \(ws.notice) \(ws.block?.name ?? "-")", code: 1)
  }
  try await waitFor("load plugin") {
    host.hasPane(original) && host.config.object("actions")["rexstack_files"] != nil
  }
  let tab = try #require(host.sessions.flatMap(\.tabs).first {
    $0.blocks.contains { $0.id == original }
  })
  ws.select(host, tab, block: original)
  try await waitFor("project") { host.pendingTabFocus == nil && ws.block?.id == original }
  let choices = ws.choices().filter { $0.detail == "rex-stack" }
  #expect(choices.count == 7)
  #expect(choices.first { $0.id == "rexstack_tui_setup" }?.shortcut == "")
  let chords: [String: (String, UInt16, String, UInt16)] = [
    "files": ("e", 14, "e", 14), "monitor": ("m", 46, "m", 46),
    "github": ("o", 31, "o", 31), "claude": ("i", 34, "a", 0),
    "checkpoints": ("z", 6, "c", 8), "snapshot": ("s", 1, "i", 34),
  ]
  func press(
    _ letter: String, _ code: UInt16, flags: NSEvent.ModifierFlags = [], held: Bool = false
  ) throws {
    let text = flags.contains(.shift) ? letter.uppercased() : letter
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
        characters: text, charactersIgnoringModifiers: text, isARepeat: held, keyCode: code))
    try #require(ws.handle(event), "Key not handled: \(letter)")
  }
  func invoke(_ action: String) throws {
    let (chord, code, key, second) = try #require(chords[action])
    let name = "rexstack_" + action
    let expected = leader ? "cmd+p>" + key : "ctrl+alt+shift+" + chord
    try #require(ws.shortcuts.shortcuts[name] == expected, "Expected \(expected) for \(name)")
    if leader {
      try press("p", 35, flags: .command)
      try press("p", 35, flags: .command, held: true)
      try #require(ws.sequence.keys == ["cmd+p"] && ws.palette == nil)
      try press(key, second)
      try press(key, second, held: true)
    } else {
      try press(chord, code, flags: [.control, .option, .shift])
      try press(chord, code, flags: [.control, .option, .shift], held: true)
    }
    #expect(ws.sequence.isEmpty)
  }
  for action in ["files", "monitor", "github"] {
    try invoke(action)
    try await waitFor("open \(action)") {
      ws.block?.label == action && ws.block?.exited == false && host.tab?.blocks.count == 2
    }
    try invoke(action)
    try await waitFor("close \(action)") { ws.block?.id == original && host.tab?.blocks.count == 1 }
  }
  if leader {
    let files = "rexstack_files"
    try #require(ws.changeShortcut(files, from: "cmd+p>e", to: "ctrl+cmd+l") == nil)
    try press("p", 35, flags: .command)
    try press("e", 14)
    #expect(ws.sequence.isEmpty && host.tab?.blocks.count == 1)
    try press("l", 37, flags: [.control, .command])
    try await waitFor("open with new shortcut") {
      ws.block?.label == "files" && host.tab?.blocks.count == 2
    }
    try press("l", 37, flags: [.control, .command])
    try await waitFor("close with new shortcut") {
      ws.block?.id == original && host.tab?.blocks.count == 1
    }
    try #require(ws.changeShortcut(files, from: "ctrl+cmd+l", to: nil) == nil)
    #expect(ws.shortcuts.keys(for: files).isEmpty)
    try invoke("monitor")
    try await waitFor("sibling shortcut") { ws.block?.label == "monitor" }
    try invoke("monitor")
    try await waitFor("close monitor") { ws.block?.id == original && host.tab?.blocks.count == 1 }
    ws.resetShortcut(files)
  }
  // A second activation through the palette must target the same project.
  try invoke("files")
  try await waitFor("reopen files") { ws.block?.label == "files" }
  ws.perform("client.palette.toggle")
  let files = try #require(ws.palette?.choices.first { $0.id == "rexstack_files" })
  ws.dismiss(cancel: false)
  files.run()
  try await waitFor("close Files from palette") { ws.block?.id == original && host.tab?.blocks.count == 1 }

  try invoke("checkpoints")
  try await waitFor("checkpoint picker") { ws.palette?.title == "Checkpoints" }
  let turn = try #require(ws.palette?.choices.first { $0.title == "Test" })
  ws.dismiss(cancel: false)
  turn.run()
  try await waitFor("checkpoint details") { ws.palette?.choices.map(\.id) == ["show", "now", "restore"] }
  ws.dismiss()

  try invoke("claude")
  let marker = home.appendingPathComponent("ide-probe")
  try await waitFor("Claude review bridge") {
    ws.block?.label == "claude" && FileManager.default.fileExists(atPath: marker.path)
  }
  let ide = try #require(ws.block?.id)
  let stamp = try String(contentsOf: marker, encoding: .utf8).split(separator: "\n")
  try #require(stamp.count == 3 && stamp[0] == ide && stamp[1] == "true" && Int(stamp[2]) != nil)
  host.call("block.close", ["block_id": ide])
  try await waitFor("return to project") { ws.block?.id == original && host.tab?.blocks.count == 1 }

  func pngs() -> Set<URL> {
    let files = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
    return Set(files.filter { $0.pathExtension == "png" })
  }
  let before = pngs()
  try invoke("snapshot")
  try await waitFor("snapshot") {
    guard let saved = pngs().subtracting(before).first, let data = try? Data(contentsOf: saved) else { return false }
    return data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
  }
  try await waitFor("snapshot confirmation dismissed") {
    host.tab?.blocks.map(\.id) == [original]
  }
  #expect(ws.block?.id == original)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_HOST_KEYS"] == "1"))
@MainActor func desktopHostShortcuts() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  ws.shortcutOverrides = [:]
  ws.start()
  defer { ws.stop() }
  func waitFor(_ step: String, _ check: () -> Bool) async throws {
    for _ in 0..<200 {
      if check() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "\(step) \(ws.notice) \(ws.host.status) \(ws.block?.label ?? "-")", code: 1)
  }
  try await waitFor("two servers") {
    ws.hosts.count == 2 && ws.hosts.allSatisfy {
      $0.connected && $0.tab != nil && $0.config.object("actions")["mark_host"] != nil
    }
  }
  let remote = ws.hosts[1]
  let id = "host:\(remote.id):mark_host"
  ws.shortcutOverrides = [id: "ctrl+j"]
  func press(_ repeated: Bool = false) throws {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 2, windowNumber: 0,
      context: nil, characters: "j", charactersIgnoringModifiers: "j", isARepeat: repeated,
      keyCode: 38))
    #expect(ws.handle(event))
  }
  ws.select(remote, try #require(remote.tab))
  let choice = try #require(ws.choices().first { $0.id == id })
  #expect(choice.shortcut == "⌃J")
  choice.run()
  try await waitFor("palette") { ws.block?.label == "Remote palette 1" }
  try press(true)
  try press()
  try await waitFor("remote key") { ws.block?.label == "Remote key 2" }
  ws.select(ws.local, try #require(ws.local.tab))
  #expect(ws.choices().first { $0.id == id } == nil)
  #expect(ws.shortcuts.shortcuts["mark_host"] == "ctrl+j")
  choice.run()
  try press()
  try await waitFor("local key") { ws.block?.label == "Local key 1" }
  ws.select(remote, try #require(remote.tab))
  try press()
  try await waitFor("return to remote") { ws.block?.label == "Remote key 3" }
  let folder = URL(fileURLWithPath: try #require(env["SAURUS_REMOTE_PROJECT"]))
  for (text, keyCode, flags) in [("e", UInt16(14), NSEvent.ModifierFlags.control), ("j", 38, [])] {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 3, windowNumber: 0,
      context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
      keyCode: keyCode))
    try #require(ws.handle(event))
  }
  try await waitFor("start detached job on remote host") {
    FileManager.default.fileExists(atPath: folder.appendingPathComponent("started").path)
  }
  ws.select(ws.local, try #require(ws.local.tab))
  try Data().write(to: folder.appendingPathComponent("finish"))
  try await waitFor("finish on the original host") {
    remote.tab?.blocks.first?.label == "Local to Remote complete"
  }
  #expect(ws.host === ws.local && ws.block?.label == "Local key 1")

  // Run server-owned actions through the same event path as a Lua action.
  // Capture on both machines so dispatch to the wrong host fails the test.
  let clear = "com.superlogical.terminal.clear"
  let reset = "com.superlogical.terminal.reset"
  ws.shortcutOverrides[reset] = "ctrl+r"
  func key(_ text: String, _ code: UInt16, repeated: Bool = false) throws {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 5, windowNumber: 0,
      context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: repeated,
      keyCode: code))
    try #require(ws.handle(event))
  }
  func expectScreen(_ host: Saurus.Host, _ expected: String) async throws {
    var content: String?
    for _ in 0..<40 {
      content = nil
      host.terminal("format", ["trim": true]) {
        content = ($0["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      try await waitFor("capture \(host.label)") { content != nil }
      if content == expected { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    try #require(content == expected)
  }
  try await expectScreen(ws.local, "old\nLocal prompt")
  try await expectScreen(remote, "old\nRemote prompt")
  let localClear = try #require(ws.choices().first { $0.id == clear })
  #expect(localClear.detail == "Pane" && localClear.keywords.contains("scrollback"))
  #expect(localClear.shortcut == "⌃L")
  ws.select(remote, try #require(remote.tab))
  let remoteReset = try #require(ws.shortcutChoices().first { $0.id == reset })
  #expect(remoteReset.title == "Reset Terminal" && remoteReset.shortcut == "⌃R")
  localClear.run()
  try key("l", 37, repeated: true)
  try await expectScreen(remote, "old\nRemote prompt")
  try key("l", 37)
  try await expectScreen(remote, "Remote prompt")
  try key("w", 13)
  try await expectScreen(remote, "Remote prompthello")
  try await expectScreen(ws.local, "old\nLocal prompt")
  try key("r", 15)
  try await expectScreen(remote, "")
  ws.select(ws.local, try #require(ws.local.tab))
  remoteReset.run()
  try await expectScreen(ws.local, "old\nLocal prompt")
  try #require(ws.choices().first { $0.id == clear }).run()
  try await expectScreen(ws.local, "Local prompt")
}

@Test func shortcutsSharedSearchKey() {
  let key = ShortcutBindings.directoryKey
  let directory = "pane.go_to_directory"
  let previous = "client.find.previous"
  let root = ShortcutSequence()
  for (action, searching) in [(directory, false), (previous, true)] {
    let other = searching ? directory : previous
    #expect(ShortcutBindings.defaultCommand(key, searching: searching) == action)
    for map in [
      ShortcutBindings(config: ["key_steps": [bind([key], action, remove: true)]], overrides: [:]),
      ShortcutBindings(config: [:], overrides: [action: "ctrl+g"]),
    ] {
      guard
        case .unbound = map.resolve(
          key, physical: "", modes: [], sequence: root, searching: searching),
        case .pass = map.resolve(
          key, physical: "", modes: [], sequence: root, searching: !searching)
      else {
        Issue.record("Removing \(action) should leave \(other) intact")
        return
      }
      #expect(map.shortcuts[other] == key)
      #expect(map.shortcuts[action] != key)
      var menu = MenuSnapshot()
      menu.keys = map.shortcuts
      menu.searching = !searching
      #expect(menu.shortcut(other) != nil)
    }
  }
  let removed = ShortcutBindings(
    config: ["key_steps": [bind([key], "", remove: true)]], overrides: [:])
  #expect(removed.shortcuts[directory] == "")
  #expect(removed.shortcuts[previous] == "")
}

@Test @MainActor func shortcutsInOverlays() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.shortcutOverrides = [
    "client.palette.toggle": "ctrl+p", "client.find.previous": "ctrl+g",
    "pane.copy_mode.enter": "ctrl+u",
  ]
  func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> Bool {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: 0,
        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: code))
    return ws.handle(event)
  }
  ws.palette = Palette(title: "Commands")
  _ = try press("p", 35, [.shift, .command])
  #expect(ws.palette != nil)
  #expect(try press("p", 35, .control))
  #expect(ws.palette == nil)
  ws.search = true
  #expect(try press("g", 5, .control))
  #expect(try !press("g", 5, [.shift, .command]))
  #expect(try !press("g", 5, []))
  ws.search = false
  ws.copyBuffer = CopyBuffer("Sample")
  _ = try press("c", 8, [.shift, .command])
  #expect(ws.copyBuffer != nil)
  #expect(try press("u", 32, .control))
  #expect(ws.copyBuffer == nil)
}

@Test @MainActor func changeShortcutFromCommandPalette() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.shortcutOverrides = [:]
  ws.local.config = [
    "actions": ["rexstack_files": ["title": "Files", "category": "rex-stack"]],
    "key_steps": [bind(["cmd+p", "e"], "rexstack_files")],
  ]
  ws.perform("client.palette.toggle")
  let palette = try #require(ws.palette)
  #expect(palette.editsShortcuts)
  let action = try #require(palette.visibleChoices("rex-stack files").first)
  #expect(action.id == "rexstack_files" && action.shortcut == "⌘P › E")
  func press(_ held: Bool) throws -> Bool {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1, windowNumber: 0,
      context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: held,
      keyCode: 36))
    return ws.handle(event)
  }
  #expect(try press(false))
  #expect(try press(true))
  #expect(ws.paletteConfirm == 1 && ws.palette?.id == palette.id)
  ws.input("Rename Tab") { _ in Issue.record("Unexpected prompt confirmation") }
  #expect(try !press(false))
  #expect(ws.paletteConfirm == 1 && ws.palette?.editsShortcuts == false)
}

@Test @MainActor func shortcutRecorderAndMenus() throws {
  #expect(ShortcutStroke.normalize("Command + Option + CONTROL + Escape") == "ctrl+alt+cmd+esc")
  #expect(ShortcutStroke.normalize("command+shift+=") == "shift+cmd+=")
  #expect(ShortcutStroke.normalize("win+ctrl+[keyy]") == "ctrl+cmd+[KeyY]")
  #expect(ShortcutStroke.normalize("opt++") == "alt++")
  #expect(ShortcutStroke.spoken("ctrl+alt+esc>cmd+f2") == "Control Option Escape, then Command F2")
  #expect(MenuSnapshot.parse("meta+f12")?.key == KeyEquivalent("\u{f70f}"))
  #expect(MenuSnapshot.parse("option+delete")?.key == KeyEquivalent("\u{f728}"))
  #expect(MenuSnapshot.parse("ctrl+escape")?.key == .escape)
  #expect(MenuSnapshot.parse("cmd++")?.key == "+")
  #expect(MenuSnapshot.parse("ctrl+[KeyG]") == nil)
  #expect(MenuSnapshot.parse("ctrl+e>p") == nil)
  #expect(pretty("cmd+backspace") == "⌘⌫")
  #expect(GlobalShortcuts.keyCode("ctrl+shift+esc")?.0 == 53)
  #expect(GlobalShortcuts.keyCode("command+f12")?.0 == 111)
  #expect(GlobalShortcuts.keyCode("control+delete")?.0 == 117)
  let bindings = ShortcutBindings(config: [:], overrides: ["session.new": "ctrl+escape"])
  let key = ForwardedKey.logical(53, base: "", flags: .control)
  guard case .run(let command, _) = bindings.resolve(
    key, physical: "", modes: [], sequence: ShortcutSequence())
  else {
    Issue.record("A previously recorded Control Escape should fire")
    return
  }
  #expect(command.action == "session.new")
  let map = ShortcutMap(saved: ["session.new": "ctrl+escape"], lua: [])
  for key in ["ctrl+esc", "cmd+9", "ctrl+tab", "cmd+d", "meta+shift+=", "command+t"] {
    #expect(map.problem(key, for: "pane.zoom") != nil)
  }
  #expect(map.problem("control+esc", for: "session.new") == nil)
  #expect(map.problem("ctrl+tab", for: "client.tab.next") == nil)
}

@Test func shortcutFilterAlternatives() {
  let item = Choice(id: "pane.split.right", title: "Split Pane Right", run: {})
  let steps = [bind(["ctrl+b", "g"], item.id), bind(["alt+f1"], item.id)]
  let map = ShortcutBindings(config: ["key_steps": steps], overrides: [item.id: "ctrl+alt+k"])
  func hit(_ query: String) -> String? {
    map.matchingKey(ShortcutFilter(query), for: item)
  }
  #expect(hit("") == "ctrl+alt+k")
  #expect(hit("Split pane") == "ctrl+alt+k")
  #expect(hit("Option + Control + K") == "ctrl+alt+k")
  #expect(hit("⌃⌥K") == "ctrl+alt+k")
  #expect(hit("cmd+d") == "cmd+d")
  #expect(hit("Control+B") == "ctrl+b>g")
  #expect(hit("Option F1") == "alt+f1")
  #expect(hit("alt+k") == nil)
  #expect(hit("shift+cmd+right") == nil)
  let hidden = ShortcutBindings(config: ["key_steps": [bind(["cmd+d"], "other")]], overrides: [:])
  #expect(hidden.matchingKey(ShortcutFilter("cmd+d"), for: item) == nil)
}

@Test func paletteShortcutAliasesFollowRebinding() {
  let defaults = ShortcutBindings(config: [:], overrides: [:])
  #expect(defaults.displayKey(for: "session.new") == "cmd+n")
  #expect(defaults.displayKey(for: "client.window.new") == "shift+cmd+n")
  for (id, alias, original) in [
    ("client.tab.previous", "ctrl+shift+tab", "shift+cmd+["),
    ("client.tab.next", "ctrl+tab", "shift+cmd+]"),
    ("session.new.on_host", "alt+shift+cmd+n", "alt+cmd+n"),
  ] {
    #expect(ShortcutBindings.defaultCommand(alias) == id)
    #expect(ShortcutBindings.defaultCommand(original) == id)
    #expect(defaults.displayKey(for: id) == alias)
    #expect(defaults.paletteKey(for: id) == alias)
    let removed = ShortcutBindings(config: ["key_steps": [bind([alias], id, remove: true)]], overrides: [:])
    #expect(removed.displayKey(for: id) == original)
    #expect(removed.paletteKey(for: id) == original)
    let remapped = ShortcutBindings(config: ["key_steps": [bind(["ctrl+b", "a"], id)]], overrides: [:])
    #expect(remapped.displayKey(for: id) == alias)
    #expect(remapped.keys(for: id).contains("ctrl+b>a"))
  }
}

@Test @MainActor func shortcutHelpFollowsWorkspace() {
  _ = NSApplication.shared
  let ws = Workspace()
  let action = "client.tab.new"
  ws.shortcutOverrides = [:]
  #expect(ws.shortcutHelp("New Tab", action) == "New Tab (⌘T)")
  ws.local.config = ["key_steps": [bind(["cmd+t"], action, remove: true)]]
  #expect(ws.shortcutHelp("New Tab", action) == "New Tab")
  ws.local.config = ["key_steps": [bind(["ctrl+b", "c"], action)]]
  #expect(ws.shortcutHelp("New Tab", action) == "New Tab (⌘T)")
  #expect(MenuSnapshot(ws).shortcut(action)?.key == "t")
  ws.local.config = ["key_steps": [
    bind(["cmd+t"], action, remove: true), bind(["ctrl+b", "c"], action),
  ]]
  #expect(ws.shortcutHelp("New Tab", action) == "New Tab (⌃B › C)")
  #expect(MenuSnapshot(ws).shortcut(action) == nil)
  ws.shortcutOverrides = [action: "ctrl+cmd+l"]
  #expect(ws.shortcutHelp("New Tab", action) == "New Tab (⌃⌘L)")
}

@Test func shortcutLabelsPreferTheLatestSurvivingSingleStroke() {
  let id = "session.rename"
  let first = bind(["ctrl+u"], id)
  let second = bind(["ctrl+y"], id)
  let short = bind(["cmd+p", "r"], id)
  let long = bind(["cmd+p", "s", "r"], id)
  func compile(_ steps: [Object]) -> ShortcutBindings {
    ShortcutBindings(config: ["key_steps": steps], overrides: [:])
  }
  #expect(compile([short, long]).displayKey(for: id) == "cmd+p>s>r")
  #expect(compile([long, short]).displayKey(for: id) == "cmd+p>r")
  #expect(compile([first, second, short, long]).displayKey(for: id) == "ctrl+y")
  #expect(compile([second, first, short]).displayKey(for: id) == "ctrl+u")
  let removed = compile([first, second, short, bind(["ctrl+y"], id, remove: true)])
  #expect(removed.displayKey(for: id) == "ctrl+u")
  #expect(removed.keys(for: id) == ["cmd+p>r", "ctrl+u"])
  let displaced = compile([first, long, bind(["ctrl+u"], "client.tab.new")])
  #expect(displaced.displayKey(for: id) == "cmd+p>s>r")
  #expect(displaced.paletteKey(for: id) == "ctrl+u")
  #expect(removed.paletteKey(for: id) == "ctrl+u")
}

@Test func paletteShowsConfiguredKeysWhileMenusAndDispatchFollowWinners() {
  let steps = [
    bind(["cmd+t", "a"], "client.tab.new"),
    bind(["cmd+n"], "session.refresh"),
    bind(["ctrl+x"], "session.rename"), bind(["ctrl+x"], "client.tab.rename"),
    bind(["ctrl+x", "e"], "session.switch"),
    bind(["ctrl+b", "d"], "session.close"), bind(["ctrl+b", "d", "j"], "client.window.new"),
    bind(["ctrl+u"], "session.rename", mode: "custom"),
  ]
  let map = ShortcutBindings(config: ["key_steps": steps], overrides: [:])
  #expect(map.paletteKey(for: "client.tab.new") == "cmd+t")
  #expect(map.displayKey(for: "client.tab.new") == "cmd+t>a")
  #expect(map.paletteKey(for: "session.new") == "cmd+n")
  #expect(map.paletteKey(for: "session.refresh") == "cmd+n")
  #expect(map.displayKey(for: "session.new") == nil)
  for id in ["session.rename", "client.tab.rename"] {
    #expect(map.paletteKey(for: id) == "ctrl+x")
    #expect(map.keys(for: id).isEmpty)
  }
  #expect(map.paletteKey(for: "session.close") == "ctrl+b>d")
  #expect(map.keys(for: "session.close").isEmpty)
  guard case .prefix = map.resolve("ctrl+x", physical: "", modes: [], sequence: ShortcutSequence()),
    case .run(let binding, _) = map.resolve("cmd+n", physical: "", modes: [], sequence: ShortcutSequence())
  else {
    Issue.record("Palette labels must not change key routing")
    return
  }
  #expect(binding.action == "session.refresh")
  let removed = ShortcutBindings(
    config: ["key_steps": steps + [bind(["cmd+t"], "client.tab.new", remove: true)]],
    overrides: ["client.window.new": "ctrl+n"])
  #expect(removed.paletteKey(for: "client.tab.new") == "cmd+t>a")
  #expect(removed.paletteKey(for: "client.window.new") == "ctrl+n")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_KEY_FALLBACK"] != nil))
@MainActor func desktopLuaPassThrough() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let suite = "local.saurus.key-fallback." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let rex = env["SAURUS_KEYS_REX_LOCAL"] == "1"
  if rex {
    let root = URL(fileURLWithPath: try #require(env["HOME"]))
    try #require(root.lastPathComponent.hasPrefix("saurus-compare."))
    try #require(root.appendingPathComponent("Library/Application Support/rex/server.sock")
      .resolvingSymlinksInPath().path == URL(fileURLWithPath: HostEndpoint.localRexPath)
      .resolvingSymlinksInPath().path)
  }
  let prefs = HostPreferences(defaults, localServer: rex ? .rex : .saurus)
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(hostPreferences: prefs, helperURL: helper)
  ws.shortcutOverrides = [:]
  ws.horizontal = false
  ws.sidebar = true
  ws.activity = false
  ws.start()
  defer { ws.stop() }
  func waitFor(_ stage: String, _ check: () -> Bool) async throws {
    for _ in 0..<250 {
      if check() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(stage) \(ws.notice) \(ws.local.configError)", code: 1)
  }
  func stroke(
    _ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags,
    held: Bool = false, afterPress: () -> Void = {}
  ) throws {
    func event(_ type: NSEvent.EventType, repeating: Bool = false) throws -> NSEvent {
      try #require(NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: flags, timestamp: 2, windowNumber: 0,
        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: repeating,
        keyCode: code))
    }
    let down = try event(.keyDown)
    #expect(ws.handle(down))
    afterPress()
    if held {
      let repeated = try event(.keyDown, repeating: true)
      #expect(ws.handle(repeated))
    }
    let up = try event(.keyUp)
    #expect(ws.releaseForwardedKey(up) == (code != 40))
  }
  if rex {
    try await waitFor("Rex address book") { ws.hosts.count == 2 }
    let imported = ws.hosts[1]
    try #require(imported.endpoints == [env["SAURUS_TEST_PEER"] ?? ""])
    prefs.approve(imported.approvalToken)
    ws.reconnectHost(imported)
  }
  try await waitFor("two servers") {
    ws.hosts.count == 2 && ws.hosts.allSatisfy { $0.connected && $0.block != nil }
  }
  let remote = ws.hosts[1]
  for (host, dir) in [(ws.local, "HOME"), (remote, "SAURUS_KEY_FALLBACK")] {
    ws.select(host, try #require(host.tab))
    let bid = try #require(host.block?.id)
    let output = SurfaceOutput()
    func type(_ text: String) {
      output.send(host.bridge, bid, Data(text.utf8))
    }
    try stroke("/", 44, .command)
    type("π")
    try stroke("k", 40, .control)
    try stroke("b", 11, [], held: true)
    type("界")
    try stroke(".", 47, .command)
    type("sent")
    // Switch before the replies arrive. Fallback input belongs to the original pane.
    let other = host === remote ? ws.local : remote
    ws.select(other, try #require(other.tab))
    let raw = URL(fileURLWithPath: try #require(env[dir])).appendingPathComponent("keys.raw")
    try await waitFor("release on \(dir)") {
      (try? String(contentsOf: raw, encoding: .utf8))?.hasSuffix("sent") == true
    }
    #expect(ws.sidebar && !ws.activity)
    // Native callbacks can consume Control-B on behalf of a remote host.
    // The public keymap forwards it to the owning server on both panes.
    ws.select(host, try #require(host.tab))
    try stroke("b", 11, .control, held: true)
    // The terminal on each host must see the same Option translation as the
    // current Mac, including when a local callback declines a repeated key.
    let left = NSEvent.ModifierFlags.option.union(.init(rawValue: UInt(NX_DEVICELALTKEYMASK)))
    let right = NSEvent.ModifierFlags.option.union(.init(rawValue: UInt(NX_DEVICERALTKEYMASK)))
    ws.prefs["terminal.keyboard.option"] = "left_sends_alt"
    try stroke("∫", 11, left, held: true) {
      // Changes apply to the next key, not to this repeat or release.
      ws.prefs["terminal.keyboard.option"] = "composes_characters"
    }
    ws.prefs["terminal.keyboard.option"] = "left_sends_alt"
    try stroke("∫", 11, right)
    ws.prefs["terminal.keyboard.option"] = "right_sends_alt"
    try stroke("k", 40, .control)
    try stroke("⁄", 18, right.union(.shift))
    type("done")
    try await waitFor("conditional key on \(dir)") {
      (try? String(contentsOf: raw, encoding: .utf8))?.hasSuffix("done") == true
    }
    if rex && host === remote {
      #expect(ws.sidebar)
      let namedAction = try activityKey("j", 38, .control)
      try #require(ws.handle(namedAction))
      try await waitFor("routed action from Rex") { !ws.sidebar }
    }
    #expect(ws.sidebar == (host === ws.local))
  }
}
