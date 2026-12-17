import AppKit
import SwiftUI
import Testing

@testable import Saurus

private func namedSession(_ name: String, _ titles: [String]) -> Session {
  let windows: [Object] = titles.enumerated().map { index, title in
    let id = "\(name)-\(index)"
    let pane: Object = [
      "block_id": id + "-pane", "session_id": name, "window_id": id,
      "program": index == 0 ? "claude" : "codex", "cwd": "/projects/\(name)",
    ]
    return [
      "window_id": id, "label": title, "focused_block_id": pane.text("block_id"),
      "layers": [["layer_id": id + "-layer", "blocks": [pane]]],
    ]
  }
  return Session(["session_id": name, "label": name, "windows": windows])
}

@MainActor private func paletteWorkspace() -> Workspace {
  let ws = activityFixture()
  ws.local.sessions = [
    namedSession("zephyr-patrol", ["Ember journal", "Atlas tests"]),
    namedSession("zephyr-build", ["Builder"]),
    namedSession("home", ["Notes"]), namedSession("Quick Terminal", ["Zephyr hidden"]),
  ]
  ws.local.active = "home"
  ws.unread = ["zephyr-patrol-0", "zephyr-build-0"]
  ws.refresh()
  ws.perform("client.palette.toggle")
  return ws
}

@Test @MainActor func commandPaletteSearchAndLiveSelection() throws {
  let ws = paletteWorkspace()
  let model = try #require(ws.palette)
  func results(_ query: String) -> [CommandResults.Row] {
    CommandResults(ws, model: model, query: query).rows
  }
  let initial = results("")
  #expect(initial.prefix(8).map(\.title) == [
    "Change Session…", "Rename Session", "Rename Tab", "Add Remote Host…",
    "New Session", "New Tab", "Go to Directory…", "New Window",
  ])
  #expect(initial.first?.unread == true && initial.allSatisfy { $0.heading == nil })
  let found = results("ZePhYr")
  #expect(found.compactMap(\.heading) == [.sessions, .tabs])
  #expect(found.map(\.title) == [
    "zephyr-build", "zephyr-patrol", "Builder", "Ember journal", "Atlas tests",
  ])
  #expect(found.map(\.unread) == [true, true, true, true, false])
  #expect(found.allSatisfy { $0.choice == nil })
  #expect(results("new tab").first?.choice?.id == "client.tab.new")
  #expect(results("new tab").dropFirst().first?.choice?.id == "client.tab.move_to_new_window")
  #expect(results("home").prefix(2).map(\.current) == [true, true])
  #expect(results("patrol atlas").first?.title == "Atlas tests")
  #expect(results("zzzqqq000000").isEmpty)
  ws.collapsed = [ws.local.id, "zephyr-patrol"]
  ws.local.sessions[0].active = "zephyr-patrol-1"
  found[1].open(in: ws)
  #expect(ws.tab?.id == "zephyr-patrol-1" && ws.collapsed.isEmpty)
  ws.local.sessions[0].tabs.removeFirst()
  found[3].open(in: ws)
  #expect(ws.tab?.id == "zephyr-patrol-1")
}

@Test @MainActor func commandPaletteIdentifiesServersAndFilters() throws {
  let ws = paletteWorkspace()
  let remote = Host("studio", "Studio", "unix:///tmp/palette-test")
  remote.connected = true
  remote.sessions = ws.local.sessions
  ws.hosts.append(remote)
  ws.dismiss()
  ws.perform("client.palette.toggle")
  let model = try #require(ws.palette)
  #expect(model.choices.prefix(9).map(\.title) == [
    "Change Session…", "Rename Session", "Rename Tab", "Switch Host", "Add Remote Host…",
    "Disconnect Host…", "Remove Host…", "New Session", "New Session on Host…",
  ])
  func matches() -> [CommandResults.Row] {
    CommandResults(ws, model: model, query: "Atlas tests").rows
  }
  let tabs = matches()
  #expect(tabs.count == 2 && Set(tabs.map(\.id)).count == 2)
  let target = try #require(tabs.first { $0.host === remote })
  #expect(target.subtitle.contains("Studio"))
  ws.hostFilter = .only([ws.local.id])
  #expect(matches().count == 1)
  ws.hostFilter = .all
  remote.connected = false
  target.open(in: ws)
  #expect(ws.host === ws.local && matches().count == 1)
  remote.connected = true
  target.open(in: ws)
  #expect(ws.host === remote && ws.tab?.label == "Atlas tests")
}

@Test @MainActor func undoCloseTimeInSettingsAndPalette() throws {
  let saved = UserDefaults.standard.object(forKey: "preferences")
  defer { UserDefaults.standard.set(saved, forKey: "preferences") }
  let ws = paletteWorkspace()
  let setting = UndoCloseTime.setting
  #expect(ws.undoSeconds == 60 && UndoCloseTime.label(ws.undoSeconds) == "1 min")
  ws.prefs[setting.id] = "30"
  #expect(ws.undoSeconds == 30)
  ws.prefs[setting.id] = "600"
  #expect(ws.undoSeconds == 300 && ws.option(setting.id) == "300")
  #expect(UndoCloseTime.label(ws.undoSeconds) == "5 min")
  ws.prefs[setting.id] = "nan"
  #expect(ws.undoSeconds == 60)
  let model = try #require(ws.palette)
  let row = try #require(CommandResults(ws, model: model, query: "change undo close time").rows.first)
  #expect(row.id == .command(setting.action))
  #expect(row.title == "Change Undo Close Time")
  row.open(in: ws)
  let prompt = try #require(ws.palette?.accept)
  prompt("Off")
  #expect(ws.undoSeconds == 0 && UndoCloseTime.label(ws.undoSeconds) == "Off")
  prompt("75")
  #expect(UndoCloseTime.label(ws.undoSeconds) == "1 min 15 sec")
  for (args, expected) in [(["value": 1.7] as Object, 2), (["increase": 500], 300),
                           (["decrease": 350], 0), (["reset": true], 60)] {
    try #require(ClientActions.accepts(setting.action, args))
    ws.change(setting, args)
    #expect(ws.undoSeconds == expected && ws.prefs[setting.id] == String(expected))
  }
}

@Test @MainActor func commandPaletteAbbreviations() throws {
  let ws = paletteWorkspace()
  let model = try #require(ws.palette)
  func results(_ query: String) -> [CommandResults.Row] {
    CommandResults(ws, model: model, query: query).rows
  }
  #expect(results("zPb").map(\.title) == ["zephyr-build", "Builder"])
  #expect(results("atls").first?.title == "Atlas tests")
  #expect(results("atls").contains { $0.title == "Auto Color Scheme" && $0.current })
  #expect(results("system color scheme").first?.title == "Auto Color Scheme")
  #expect(results("ntb").prefix(2).map(\.title) == ["New Tab", "Show Next Tab"])
  #expect(results("mtssn").contains { $0.id == .moveTab })
  #expect(results("tab").prefix(8).map(\.title) == [
    "Tabs Above", "Tabs Below", "Tabs on the Left", "Tabs on the Right",
    "New Tab", "Mute Tab", "Close Tab", "Rename Tab",
  ])
  #expect(results("tab icon count").first?.title == "Change Tab Icon Count")
  #expect(results("restore split").first?.id == .command("session.undo_close"))
  #expect(results("zpb").last?.id == .tab(ws.local.id, "zephyr-build-0"))
  // A literal tab title wins over an accidental subsequence in a session.
  ws.local.sessions.append(namedSession("alphabet-list", ["atls"]))
  let exact = try #require(results("atls").first)
  #expect(exact.id == .tab(ws.local.id, "alphabet-list-0"))
  exact.open(in: ws)
  #expect(ws.tab?.label == "atls")
  // Don't match a long path or an alias by taking unrelated initials.
  let search = ActionSearch.Query("zpb")
  #expect(search.score("zsh", context: "/Users/zed/project/build") == nil)
  #expect(Palette(title: "Pick", choices: model.choices).visibleChoices("ntb").isEmpty)
}

@Test @MainActor func commandPaletteTabPlacement() throws {
  let ws = paletteWorkspace()
  let model = try #require(ws.palette)
  func rows() -> [CommandResults.Row] { CommandResults(ws, model: model, query: "tab").rows }
  for layout in ["right", "above", "below", "left"] {
    let row = try #require(rows().first { $0.id == .setting(ToolbarLayout.setting.action, layout) })
    #expect(row.choice == nil)
    row.open(in: ws)
    #expect(ws.option(ToolbarLayout.key) == layout)
    #expect(rows().filter(\.current).map(\.id) == [.setting(ToolbarLayout.setting.action, layout)])
    #expect(ws.sidebar == ["left", "right"].contains(layout))
    #expect(ws.bottomToolbar == (layout == "below"))
  }
  let activity = try #require(rows().first { $0.title == "Hide Activity in Tabs" })
  activity.open(in: ws)
  #expect(!ws.enabled("notifications.activity.tab_activity"))
  #expect(rows().contains { $0.title == "Show Activity in Tabs" })
}

extension WorkspaceInteractionTests {
  @Test @MainActor func commandPaletteKeyboardAndLayout() async throws {
    let ws = paletteWorkspace()
    let model = try #require(ws.palette)
    let frame = CGRect(x: 0, y: 0, width: 780, height: 610)
    let view = NSHostingView(rootView: PaletteView(ws: ws, model: model)
      .frame(width: frame.width, height: frame.height))
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.contentView = view
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    func settle() async throws {
      try await Task.sleep(for: .milliseconds(85))
      view.layoutSubtreeIfNeeded()
    }
    func input(_ parent: NSView) -> NSTextField? {
      if let field = parent as? SearchInput.Field { return field }
      for child in parent.subviews {
        if let found = input(child) { return found }
      }
      return nil
    }
    try await settle()
    let card = try #require(model.card.view)
    let field = try #require(input(view))
    let delegate = try #require(field.delegate as? SearchInput.Coordinator)
    #expect(field.placeholderString == "Search commands, sessions, and tabs…")
    #expect(card.bounds.size == CGSize(width: 330, height: 500))
    func search(_ text: String) async throws {
      field.stringValue = text
      delegate.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
      try await settle()
    }
    if let folder = ProcessInfo.processInfo.environment["SAURUS_COMMAND_PROOFS"] {
      for dark in [true, false] {
        ws.dark = dark
        ws.theme = dark ? "Charcoal Atelier" : "Buttercream Diner"
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for query in ["", "zephyr", "new tab", "zzzqqq000000", "zpb", "atls", "ntb", "tab"] {
          try await search(query)
          let area = view.convert(card.bounds, from: card)
          let rep = try #require(view.bitmapImageRepForCachingDisplay(in: area))
          view.cacheDisplay(in: area, to: rep)
          let file = (dark ? "dark" : "light") + "-" + query + ".png"
          try rep.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: folder).appendingPathComponent(file))
        }
      }
    }
    try await search("zephyr")
    #expect(abs(card.bounds.height - 335) < 3)
    ws.paletteConfirm += 1
    try await settle()
    #expect(window.attachedSheet == nil)
    ws.paletteStep += 3
    try await settle()
    #expect(delegate.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(ws.tab?.label == "Ember journal" && ws.palette == nil)
  }
}
