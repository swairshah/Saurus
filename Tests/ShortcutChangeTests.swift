import AppKit
import SwiftUI
import Testing

@testable import Saurus

private func actionMap(_ id: String = "rexstack_files", number: Int = 1) -> Object {
  let definitions: [Object] = [
    ["op": "bind", "keys": ["ctrl+e"], "action": id],
    [
      "op": "bind", "keys": ["cmd+p", "e"], "action": id,
      "args": [
        "file": "two \" words", "enabled": true, "index": number,
        "nested": ["order": [2, 3]],
      ] as Object,
    ],
    ["op": "bind", "keys": ["cmd+p", "m"], "action": "rexstack_monitor"],
  ]
  return [
    "actions": [id: ["title": "Files"], "rexstack_monitor": ["title": "Monitor"]],
    "key_steps": definitions,
  ]
}

@Test @MainActor func shortcutEditLuaPrefixAndArguments() throws {
  let ws = Workspace()
  ws.local.config = actionMap()
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  let id = "rexstack_files"
  #expect(ws.shortcuts.keys(for: id) == ["cmd+p>e", "ctrl+e"])
  #expect(ws.changeShortcut(id, from: "cmd+p>e", to: "ctrl+alt+f") == nil)
  #expect(ws.shortcuts.keys(for: id) == ["ctrl+alt+f", "ctrl+e"])
  func resolved(_ key: String, prefix: [String] = []) -> ShortcutBindings.Match {
    ws.shortcuts.resolve(key, physical: "", modes: [], sequence: .init(keys: prefix))
  }
  guard case .prefix = resolved("cmd+p"),
    case .run(let monitor, _) = resolved("m", prefix: ["cmd+p"]),
    case .cancel = resolved("e", prefix: ["cmd+p"]),
    case .run(let files, _) = resolved("ctrl+alt+f")
  else {
    Issue.record("Editing the E key should leave the M shortcut active")
    return
  }
  #expect(monitor.action == "rexstack_monitor")
  #expect(files.action == id && files.args["index"] as? Int == 1)
  let exported = ws.recordedShortcuts.export
  #expect(exported.contains(#"rex.unbind("cmd+p>e", "rexstack_files")"#))
  #expect(exported.contains(#"rex.bind("ctrl+alt+f", "rexstack_files","#))
  #expect(exported.contains(#"["enabled"] = true"#))
  #expect(exported.contains(#"["index"] = 1"#))
  #expect(exported.contains(#"["order"] = { 2, 3 }"#))
  #expect(exported.contains(#""two \034 words""#))
  if let path = ProcessInfo.processInfo.environment["SAURUS_SHORTCUT_EXPORT"] {
    try exported.write(toFile: path, atomically: true, encoding: .utf8)
  }
  ws.local.config = actionMap(number: 2)
  guard case .run(let after, _) = resolved("ctrl+alt+f") else {
    Issue.record("Missing key after reload")
    return
  }
  #expect(after.args["index"] as? Int == 2)
  ws.local.config = actionMap("replacement")
  #expect(ws.shortcuts.applied.isEmpty)
  #expect(ws.recordedShortcuts.export.isEmpty)
  #expect(ws.shortcuts.keys(for: "replacement") == ["cmd+p>e", "ctrl+e"])
  ws.local.config = actionMap()
  #expect(ws.changeShortcut(id, from: "ctrl+alt+f", to: nil) == nil)
  #expect(ws.shortcuts.keys(for: id) == ["ctrl+e"])
  #expect(ws.recordedShortcuts.export == #"rex.unbind("cmd+p>e", "rexstack_files")"#)
  #expect(ws.shortcutEdits.count == 1)
  ws.resetShortcut(id)
  #expect(ws.shortcuts.keys(for: id) == ["cmd+p>e", "ctrl+e"])
}

@Test func shortcutSequenceSyntaxAndCollisions() {
  #expect(ShortcutSequence.parse("command+P > Shift+X > [keyc]")?.keys == ["cmd+p", "shift+x", "[KeyC]"])
  #expect(ShortcutSequence.parse("ctrl+>>z")?.keys == ["ctrl+>", "z"])
  #expect(ShortcutSequence.parse("cmd++>>")?.keys == ["cmd++", ">"])
  #expect(ShortcutSequence.parse("cmd+p>>c") == nil)
  #expect(ShortcutSequence.parse("cmd+p>") == nil)
  #expect(pretty("cmd+p>>") == "⌘P › >")
  #expect(pretty("ctrl+[KeyQ]>[Digit6]>[ArrowUp]") == "⌃Q › 6 › ↑")
  #expect(pretty("alt+[Space]") == "⌥Space")
  #expect(pretty("cmd+[Numpad2]") == "⌘Numpad2")
  #expect(pretty("ctrl+[BracketLeft]") == "⌃[")
  #expect(pretty("ctrl+[Backspace]") == "⌃⌫")
  #expect(pretty("ctrl+[F4]") == "⌃F4")
  #expect(ShortcutStroke.spoken("cmd+p>>") == "Command P, then >")
  let map = ShortcutMap(saved: ["session.new": "ctrl+b>x"], lua: ["cmd+p>e"])
  for invalid in ["cmd+q>x", "x>cmd+p", "cmd+p>", "ctrl+b", "ctrl+b>x", "ctrl+b>x>z"] {
    #expect(map.problem(invalid, for: "pane.zoom") != nil)
  }
  #expect(map.problem("ctrl+b>c", for: "pane.zoom") == nil)
  #expect(map.problem("cmd+p>c", for: "client.quick_terminal.toggle") != nil)
  #expect(map.shadowsLua("cmd+p>e>x") && !map.shadowsLua("cmd+p>m"))
}

@Test @MainActor func shortcutSequenceIsScopedToTheSelectedServer() throws {
  let ws = Workspace()
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.local.config = actionMap()
  let hosts = [Saurus.Host("alpha", "Alpha", "unix:///a"), Saurus.Host("beta", "Beta", "unix:///b")]
  for host in hosts {
    host.connected = true
    host.config = ["actions": ["checkpoints": ["title": host.label + " Checkpoints"]]]
    ws.hosts.append(host)
    ws.host = host
    try #require(ws.changeShortcut("host:\(host.id):checkpoints", from: nil, to: "cmd+p>c") == nil)
  }
  let suite = "local.saurus.bindings." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(ws.shortcutOverrides, forKey: "shortcuts")
  ws.shortcutOverrides = try #require(defaults.dictionary(forKey: "shortcuts") as? [String: String])
  for host in hosts + [ws.local] {
    ws.host = host
    ws.sequence = .init(keys: ["cmd+p"])
    let hints = Dictionary(uniqueKeysWithValues: ShortcutOverlay(ws: ws).choices)
    #expect(hints["e"] == "Files" && hints["m"] == "Monitor")
    if host === ws.local {
      #expect(hints["c"] == nil)
    } else {
      #expect(hints["c"] == host.label + " Checkpoints")
      #expect(ws.shortcuts.keys(for: "host:\(host.id):checkpoints") == ["cmd+p>c"])
    }
  }
}

@Test @MainActor func shortcutSequencesReloadWithArgumentsAndRestoreSiblings() throws {
  let ws = Workspace()
  ws.local.config = actionMap()
  ws.shortcutEdits = []
  ws.shortcutOverrides = [:]
  let files = "rexstack_files"
  try #require(ws.changeShortcut(files, from: "cmd+p>e", to: "command+p>f") == nil)
  try #require(ws.changeShortcut("copy/left", from: "h", to: "g>h") == nil)
  let exported = ws.recordedShortcuts.export
  #expect(exported.contains(#"rex.bind("cmd+p>f", "rexstack_files","#))
  #expect(exported.contains(#"rex.bind("copy/g>h", "pane.copy_mode.move","#))
  let stored = try JSONEncoder().encode(ws.shortcutEdits)
  let bindings = ShortcutBindings(
    config: actionMap(number: 3), overrides: [:],
    edits: try JSONDecoder().decode([ShortcutEdit].self, from: stored))
  let prefix = ShortcutSequence(keys: ["cmd+p"])
  guard case .prefix = bindings.resolve("cmd+p", physical: "", modes: [], sequence: .init()),
    case .run(let action, _) = bindings.resolve("f", physical: "", modes: [], sequence: prefix),
    case .run(let monitor, _) = bindings.resolve("m", physical: "", modes: [], sequence: prefix),
    case .run(let copy, _) = bindings.resolve(
      "h", physical: "", modes: [], sequence: .init(mode: "copy", keys: ["g"]))
  else {
    Issue.record("Expected a two-key shortcut after restoring the saved settings")
    return
  }
  #expect(action.action == files && action.args["index"] as? Int == 3)
  #expect(monitor.action == "rexstack_monitor")
  #expect(CopyShortcut.matches(copy)?.id == "copy/left")
  try #require(ws.changeShortcut(files, from: "cmd+p>f", to: "cmd+p>e") == nil)
  #expect(ws.shortcuts.keys(for: files) == ["cmd+p>e", "ctrl+e"])
  #expect(ws.shortcutEdits.count == 1)
}

@Test @MainActor func shortcutAliasRemovalAndScope() throws {
  let ws = Workspace()
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  let split = "pane.split.right"
  #expect(ws.shortcutHelp("Split Right", split) == "Split Right (⌘D)")
  #expect(ws.shortcutHelp("Split Down", "pane.split.down") == "Split Down (⇧⌘D)")
  #expect(ws.changeShortcut(split, from: "cmd+d", to: nil) == nil)
  #expect(ws.shortcutHelp("Split Right", split) == "Split Right (⇧⌘→)")
  #expect(ws.shortcuts.keys(for: split) == ["shift+cmd+right"])
  #expect(ws.shortcuts.overlayAction("cmd+d", physical: "") == nil)
  #expect(ws.recordedShortcuts.problem("cmd+d", for: "client.tab.new") == nil)
  #expect(ws.changeShortcut(split, from: "shift+cmd+right", to: "ctrl+cmd+l") == nil)
  #expect(ws.recordedShortcuts.problem("ctrl+cmd+l", for: "client.tab.new") != nil)
  #expect(MenuSnapshot(ws).shortcut(split)?.key == "l")
  let alias = try #require(ws.shortcutEdits.first)
  ws.resetShortcut(split, only: alias)
  #expect(ws.shortcuts.keys(for: split) == ["ctrl+cmd+l", "cmd+d"])
  #expect(ws.shortcutHelp("Split Right", split) == "Split Right (⌃⌘L)")
  #expect(ws.changeShortcut("client.find.previous", from: "shift+cmd+g", to: nil) == nil)
  var menu = MenuSnapshot(ws)
  #expect(menu.shortcut("pane.go_to_directory") != nil)
  menu.searching = true
  #expect(menu.shortcut("client.find.previous") == nil)
  #expect(ws.changeShortcut("copy/left", from: "left", to: "x") == nil)
  #expect(ws.shortcuts.keys(for: "copy/left") == ["x", "h"])
  #expect(ws.recordedShortcuts.export.contains(#"rex.unbind("copy/left", "pane.copy_mode.move")"#))
  #expect(
    ws.recordedShortcuts.export.contains(
      #"rex.bind("copy/x", "pane.copy_mode.move", { ["to"] = "left" })"#))
  ws.resetShortcut("copy/left")
  #expect(ws.shortcuts.keys(for: "copy/left") == ["h", "left"])
  let suite = "Saurus-Edits-" + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(try JSONEncoder().encode(ws.shortcutEdits), forKey: "shortcutEdits")
  #expect(ShortcutEdit.load(defaults) == ws.shortcutEdits)
}

@Test @MainActor func shortcutMenuContextSurvivesSettingsFocus() throws {
  let context = MenuContext()
  let first = Workspace(), other = Workspace()
  for ws in [first, other] {
    ws.shortcutOverrides = [:]
    ws.shortcutEdits = []
  }
  let id = "client.tab.new"
  context.activate(first)
  #expect(context.resolve(nil).shortcut(id)?.key == "t")
  #expect(first.changeShortcut(id, from: "cmd+t", to: "ctrl+cmd+l") == nil)
  context.update(MenuSnapshot(first), from: first)
  #expect(context.resolve(nil).shortcut(id)?.key == "l")
  #expect(context.resolve(nil).shortcut(id)?.modifiers == [.command, .control])
  context.update(MenuSnapshot(other), from: other)
  #expect(context.resolve(nil).shortcut(id)?.key == "l")
  #expect(context.resolve(MenuSnapshot(other)).shortcut(id)?.key == "t")
  #expect(first.changeShortcut(id, from: "ctrl+cmd+l", to: nil) == nil)
  context.update(MenuSnapshot(first), from: first)
  #expect(context.resolve(nil).shortcut(id) == nil)
  context.activate(other)
  #expect(context.resolve(nil).shortcut(id)?.key == "t")
}

@Test @MainActor func shortcutRecorderOriginsAndUnavailableKeys() throws {
  let ws = Workspace()
  ws.shortcutEdits = []
  ws.shortcutOverrides = ["old_plugin": "alt+cmd+j"]
  ws.local.config = actionMap()
  #expect(ws.shortcuts.overlayAction("alt+cmd+j", physical: "") == nil)
  let id = "rexstack_files"
  #expect(ws.recordedShortcuts.unavailable(choices: ws.shortcutChoices()) == ["old_plugin"])
  #expect(ws.recordedShortcuts.origin(id, key: "cmd+p>e") == "init.lua")
  #expect(ws.recordedShortcuts.origin("client.tab.new", key: "cmd+t") == "Built-in")
  #expect(ws.changeShortcut(id, from: "ctrl+e", to: "ctrl+alt+e") == nil)
  #expect(ws.recordedShortcuts.origin(id, key: "ctrl+alt+e") == "Settings")
  ws.local.config = actionMap("different")
  #expect(ws.changeShortcut(id, from: "ctrl+alt+e", to: "ctrl+cmd+l") != nil)
  #expect(ws.recordedShortcuts.unavailable(choices: ws.shortcutChoices()) == ["old_plugin", id])
  ws.resetShortcut("old_plugin")
  #expect(ws.recordedShortcuts.unavailable(choices: ws.shortcutChoices()) == [id])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_RECORDER_PROOFS"] != nil))
@MainActor func shortcutRecorderPresentation() async throws {
  _ = NSApplication.shared
  let folder = try #require(ProcessInfo.processInfo.environment["SAURUS_RECORDER_PROOFS"])
  let ws = Workspace()
  ws.shortcutEdits = []
  ws.shortcutOverrides = [:]
  ws.local.config = actionMap()
  let id = "rexstack_files"
  #expect(ws.changeShortcut(id, from: "ctrl+e", to: "ctrl+alt+e") == nil)
  ws.perform("client.palette.toggle")
  ws.palette?.text = "Files"
  let model = try #require(ws.palette)
  let choice = try #require(model.visibleChoices("Files").first { $0.id == id })
  func capture<V: View>(_ source: V, _ file: String, _ dark: Bool) async throws {
    let view = NSHostingView(rootView: source)
    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.frame = CGRect(origin: .zero, size: view.fittingSize)
    let window = NSWindow(
      contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = view.appearance
    window.contentView = view
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(180))
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let path = URL(fileURLWithPath: folder).appendingPathComponent(
      file + (dark ? "-dark" : "") + ".png")
    try rep.representation(using: .png, properties: [:])?.write(to: path)
    guard file == "recorder" else { return }
    // Select Record sequence in the rendered sheet. Keep the profile
    // untouched by checking the accessible value before saving.
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      window.sendEvent(try #require(NSEvent.mouseEvent(
        with: type, location: CGPoint(x: 28, y: view.bounds.height - 186), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
    }
    // SwiftUI can reuse the capture view or replace it. Wait for a focused
    // view after the toggle has updated the sheet.
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
    for _ in 0..<100 {
      if window.firstResponder is NSView { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    let receiver = try #require(window.firstResponder as? NSView)
    func key(_ text: String, _ code: UInt16, cmd: Bool = false, repeatKey: Bool = false) throws -> NSEvent {
      try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: cmd ? [.command] : [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: repeatKey, keyCode: code))
    }
    let leader = try key("p", 35, cmd: true)
    try #require(receiver.performKeyEquivalent(with: leader))
    receiver.keyDown(with: try key("c", 8))
    receiver.keyDown(with: try key("c", 8, repeatKey: true))
    for _ in 0..<100 {
      if receiver.accessibilityValue() as? String == "Command P, then C" { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(receiver.accessibilityValue() as? String == "Command P, then C")
    view.cacheDisplay(in: view.bounds, to: rep)
    let sequence = path.deletingLastPathComponent().appendingPathComponent(
      dark ? "sequence-dark.png" : "sequence.png")
    try rep.representation(using: .png, properties: [:])?.write(to: sequence)
  }
  for dark in [false, true] {
    ws.dark = dark
    try await capture(
      ShortcutSheet(ws: ws, choice: choice, preferring: "cmd+p>e")
        .background(Color(nsColor: .windowBackgroundColor)), "recorder", dark)
    try await capture(
      PaletteView(ws: ws, model: model).frame(width: 670, height: 365)
        .background(ws.background), "command", dark)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_RECORDER_PROOFS"] != nil))
@MainActor func shortcutPaletteReturnsFromRecorder() async throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.shortcutEdits = []
  ws.shortcutOverrides = [:]
  ws.local.config = actionMap()
  ws.perform("client.palette.toggle")
  ws.palette?.text = "Files"
  let model = try #require(ws.palette)
  let view = NSHostingView(
    rootView: PaletteView(ws: ws, model: model).frame(width: 730, height: 520))
  let window = NSWindow(
    contentRect: NSRect(x: -8000, y: -8000, width: 730, height: 520),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.contentView = view
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer {
    if let attached = window.attachedSheet { window.endSheet(attached) }
    window.orderOut(nil)
  }
  func key(_ win: NSWindow, escape: Bool) throws -> NSEvent {
    let text = escape ? "\u{1b}" : "\r"
    return try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: escape ? [] : [.command],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
        context: nil,
        characters: text, charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: escape ? 53 : 36))
  }
  func search(_ node: NSView) -> NSTextField? {
    if let field = node as? NSTextField, field.placeholderString == model.title { return field }
    return node.subviews.compactMap(search).first
  }
  view.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(180))
  #expect(search(view)?.stringValue == "Files")
  #expect(try ws.handle(key(window, escape: false)))
  for _ in 0..<100 where window.attachedSheet == nil {
    try await Task.sleep(for: .milliseconds(20))
  }
  let sheet = try #require(window.attachedSheet)
  try await Task.sleep(for: .milliseconds(350))
  let escape = try key(sheet, escape: true)
  if sheet.contentView?.performKeyEquivalent(with: escape) != true {
    sheet.firstResponder?.keyDown(with: escape)
  }
  for _ in 0..<100 where window.attachedSheet != nil {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(window.attachedSheet == nil)
  #expect(ws.palette?.id == model.id)
  #expect(search(view)?.stringValue == "Files")
  #expect(ws.shortcutEdits.isEmpty && ws.shortcutOverrides.isEmpty)
}

@Test @MainActor func hostLuaShortcutsRequireAnExplicitMatchOnThisMac() throws {
  let suite = "local.saurus.host.shortcuts." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let profile = HostPreferences(defaults)
  let ws = Workspace(hostPreferences: profile)
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  let files = "rexstack_files", monitor = "rexstack_monitor"
  let host = Saurus.Host("lab", "Lab", "unix:///remote")
  host.connected = true
  ws.hosts.append(host)
  ws.host = host
  var config = actionMap(number: 7)
  var actions = config.object("actions")
  for id in ["client.settings", "pane.split.down", "__key_helper", "host:other:helper"] {
    actions[id] = ["title": id]
  }
  config["actions"] = actions
  ws.local.config = config
  host.config = ["actions": actions.merging(["remote_only": ["title": "New"]]) { a, _ in a }]
  #expect(ws.matchingHostShortcuts == [files, monitor])
  #expect(ws.shortcutDestination(files) == files)
  ws.updateHostShortcuts([files, "remote_only", "client.settings", "pane.split.down"], on: host)
  let routed = "host:lab:" + files
  #expect(HostPreferences(defaults).hostShortcuts(host) == [files])
  #expect(ws.shortcutDestinations == [files: routed])
  #expect(ws.shortcutDestination(monitor) == monitor)
  #expect(ws.shortcuts.paletteKey(for: files, routes: ws.shortcutDestinations) == nil)
  #expect(ws.shortcuts.paletteKey(for: routed, routes: ws.shortcutDestinations) != nil)
  try #require(ws.changeShortcut(files, from: "cmd+p>e", to: "cmd+p>f") == nil)
  ws.sequence = ShortcutSequence(keys: ["cmd+p"])
  #expect(ShortcutOverlay(ws: ws).choices.contains { $0 == "f" && $1 == "Files · Lab" })
  guard case .run(let bound, _) = ws.shortcuts.resolve("f", physical: "", modes: [], sequence: ws.sequence)
  else { Issue.record("missing shortcut"); return }
  #expect(ws.shortcutDestination(bound.action) == routed && bound.args["index"] as? Int == 7)
  #expect(HostPreferences(defaults, localServer: .rex).hostShortcuts(host).isEmpty)
  host.record = ["endpoints": ["unix:///different"]]
  #expect(ws.shortcutDestination(files) == files)
  host.record = [:]
  host.config = [:]
  #expect(ws.shortcutDestination(files) == routed && ws.remoteAction(routed) == nil)
  let event = try #require(NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0,
    context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
  #expect(ws.handle(event))
  #expect(ws.notice.contains("unavailable on Lab"))
  ws.host = ws.local
  #expect(ws.shortcutDestination(files) == files)
  ws.host = host
  ws.updateHostShortcuts([], on: host)
  #expect(ws.shortcutDestinations.isEmpty)
}
