import AppKit
import SwiftUI
import Testing

@testable import Saurus

func pickerSession(_ name: String, count: Int = 1) -> Session {
  let tabs: [Object] = (0..<count).map { i in
    let id = "\(name)-\(i)"
    let pane: Object = [
      "block_id": id + "-pane", "session_id": name, "window_id": id, "program": "zsh",
    ]
    return [
      "window_id": id, "focused_block_id": id + "-pane",
      "layers": [["layer_id": id + "-layer", "blocks": [pane]]],
    ]
  }
  return Session(["session_id": name, "label": name, "windows": tabs])
}

@MainActor private func switcherWorkspace() -> Workspace {
  let ws = activityFixture()
  ws.shortcutEdits = []
  ws.local.sessions = [
    pickerSession("zephyr-patrol", count: 2), pickerSession("zephyr-build"),
    pickerSession("home"), pickerSession("Quick Terminal"),
  ]
  ws.local.active = "home"
  ws.unread = ["zephyr-patrol-0", "zephyr-build-0"]
  ws.refresh()
  return ws
}

@Test @MainActor func sessionPickerFilteringAndCreation() throws {
  let ws = switcherWorkspace()
  ws.perform("session.switch")
  let model = try #require(ws.palette)
  #expect(model.title == "Filter or create…" && model.sessionPicker?.prefix == nil)
  func results(_ text: String) -> [CommandResults.Row] {
    CommandResults(ws, model: model, query: text).rows
  }
  let initial = results("")
  #expect(initial.map(\.title) == ["zephyr-patrol", "zephyr-build", "home", "New Session"])
  #expect(initial.filter(\.unread).map(\.title) == ["zephyr-patrol", "zephyr-build"])
  #expect(initial.filter(\.current).map(\.title) == ["home"])
  #expect(results("zep").map(\.title) == ["zephyr-build", "zephyr-patrol", "New Session"])
  #expect(results("zPb").map(\.title) == ["zephyr-build", "New Session"])
  #expect(results("zPb").last?.id == .createSession(""))
  #expect(results("my-new-lab").map(\.title) == ["New Session “my-new-lab”"])
  #expect(results("   ").last?.id == .createSession(""))
  let remote = Host("studio", "Studio", "unix:///tmp/test-studio")
  remote.connected = true
  remote.sessions = [pickerSession("home")]
  ws.hosts.append(remote)
  let homes = results("home").filter { !$0.isNewSession }
  #expect(Set(homes.map(\.id)).count == 2)
  #expect(results("studio").first?.subtitle == "Studio")
  ws.hostFilter = .only([ws.local.id])
  #expect(results("home").count == 2)
  ws.hostFilter = .all
  let other = try #require(homes.first { $0.host === remote })
  remote.connected = false
  other.open(in: ws)
  #expect(ws.host === ws.local)
  remote.connected = true
  other.open(in: ws)
  #expect(ws.host === remote && ws.tab?.id == "home-0")
  ws.dismiss()
  ws.prefs["developer.experimental.new_quick_switcher"] = "true"
  ws.perform("session.switch")
  #expect(ws.palette?.title == "Go to Anything" && ws.palette?.sessionPicker == nil)
}

@Test @MainActor func sessionPickerTransferScopeAndBack() throws {
  let ws = switcherWorkspace()
  let h = ws.local
  let remote = Host("office", "Office", "unix:///tmp/test-office")
  remote.connected = true
  remote.sessions = [pickerSession("other")]
  ws.hosts.append(remote)
  ws.perform("client.palette.toggle")
  let commands = try #require(ws.palette)
  let query = "move tab to session"
  let row = try #require(CommandResults(ws, model: commands, query: query).rows.first)
  #expect(row.id == .moveTab && row.choice == nil)
  row.open(in: ws, query: query)
  let transfer = try #require(ws.palette)
  #expect(transfer.sessionPicker?.prefix == "Move Tab to Session")
  #expect(transfer.title == "Select Session…" && transfer.listMode == .palette)
  func targets(_ query: String) -> [CommandResults.Row] {
    CommandResults(ws, model: transfer, query: query).rows
  }
  #expect(targets("").map(\.title) == ["zephyr-patrol", "zephyr-build"])
  #expect(targets("").allSatisfy { !$0.unread && !$0.current && $0.subtitle.isEmpty })
  #expect(targets("zpb").map(\.title) == ["zephyr-build"])
  #expect(targets("make-new").isEmpty)
  ws.palette?.text = "make-new"
  let escape = try activityKey("\u{1b}", 53)
  #expect(ws.handle(escape) && ws.palette?.text == "" && ws.palette?.id == transfer.id)
  #expect(ws.handle(escape) && ws.palette?.text == query && ws.palette?.commandSelection == .moveTab)
  #expect(ws.handle(escape) && ws.palette?.text == "")
  #expect(ws.handle(escape) && ws.palette == nil)
  h.active = "zephyr-build"
  #expect(targets("").isEmpty)
  h.active = "home"
  #expect(targets("").count == 2)
  h.connectionGeneration += 1
  #expect(targets("").isEmpty)
  row.open(in: ws)
  #expect(ws.palette == nil)
}

private struct PickerFixture: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    ZStack {
      ws.background
      if let model = ws.palette {
        PaletteView(ws: ws, model: model).id(model.id)
      }
    }.frame(width: 780, height: 575)
  }
}

extension WorkspaceInteractionTests {
  @Test @MainActor func sessionPickerNativeWindow() async throws {
    let ws = switcherWorkspace()
    ws.dark = true
    ws.theme = "Charcoal Atelier"
    ws.perform("session.switch")
    let view = NSHostingView(rootView: PickerFixture(ws: ws))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 575),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = view
    window.orderBack(nil)
    ws.window = window
    ws.installEventMonitor()
    defer { ws.stop(); window.orderOut(nil) }
    func settle() async throws {
      try await Task.sleep(for: .milliseconds(80))
      view.layoutSubtreeIfNeeded()
    }
    func find(_ parent: NSView) -> SearchInput.Field? {
      if let field = parent as? SearchInput.Field { return field }
      return parent.subviews.lazy.compactMap(find).first
    }
    func search(_ text: String) async throws {
      let field = try #require(find(view))
      field.stringValue = text
      field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
      try await settle()
    }
    func press(_ selector: Selector) async throws {
      let field = try #require(find(view))
      let delegate = try #require(field.delegate as? SearchInput.Coordinator)
      #expect(delegate.control(field, textView: NSTextView(), doCommandBy: selector))
      try await settle()
    }
    func capture(_ tag: String, height: CGFloat) throws {
      let card = try #require(ws.palette?.card.view)
      let rect = view.convert(card.bounds, from: card)
      #expect(rect.width == 330 && abs(rect.height - height) < 1.1)
      guard let dir = ProcessInfo.processInfo.environment["SAURUS_SWITCHER_PROOF"] else { return }
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
      view.cacheDisplay(in: rect, to: rep)
      let data = try #require(rep.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(tag + ".png"))
    }
    let down = #selector(NSResponder.moveDown(_:))
    let enter = #selector(NSResponder.insertNewline(_:))
    try await settle()
    try capture("sessions", height: 172)
    try await press(down)
    try capture("new", height: 172)
    try await press(down)
    try await press(enter)
    #expect(ws.palette == nil && ws.local.active == "zephyr-patrol")
    ws.perform("client.palette.toggle")
    try await settle()
    try await search("Change session")
    try await press(enter)
    try capture("nested", height: 172)
    try await search("my-new-lab")
    try capture("create", height: 78)
    let escape = try activityKey("\u{1b}", 53)
    #expect(ws.handle(escape))
    try await settle()
    #expect(find(view)?.stringValue == "")
    #expect(ws.handle(escape))
    try await settle()
    #expect(find(view)?.stringValue == "Change session")
    try await search("move tab to session")
    try await press(enter)
    try capture("move", height: 106)
    try await search("missing-session")
    try capture("empty", height: 88)
    try await press(enter)
    #expect(ws.palette?.sessionPicker?.transfer != nil)
    try await search("zpb")
    try capture("fuzzy", height: 78)
    ws.dismiss()
    ws.perform("client.palette.toggle")
    try await settle()
    try await search("tab icon color")
    try await press(enter)
    try capture("tab-color", height: 162)
    #expect(ws.option("interface.tabs.color") == "always")
    try await search("never")
    #expect(ws.handle(escape))
    try await settle()
    #expect(ws.handle(escape))
    try await settle()
    #expect(find(view)?.stringValue == "tab icon color")
    #expect(ws.option("interface.tabs.color") == "always")
    try await press(enter)
    try await search("active tabs")
    try await press(enter)
    #expect(ws.palette == nil && ws.option("interface.tabs.color") == "active_tabs")
    ws.perform("client.palette.toggle")
    try await settle()
    try await search("tab icon count")
    try await press(enter)
    try capture("tab-count", height: 162)
    try await press(down)
    try await press(enter)
    #expect(ws.palette == nil && ws.option("interface.tabs.count") == "0")
    ws.dark = false
    ws.theme = "Buttercream Diner"
    window.appearance = NSAppearance(named: .aqua)
    ws.perform("session.switch")
    try await settle()
    try await search("zep")
    try capture("light", height: 144)
    try await press(enter)
    #expect(ws.host === ws.local && ws.local.active == "zephyr-build")
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_PICKER_LAB"] == "1"))
@MainActor func desktopSessionPicker() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [:]
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.hostFilter = .all
  let h = Host("picker", "Lab", try #require(env["SAURUS_REORDER_ADDRESS"]))
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  func waitFor(_ description: String, until ready: () -> Bool) async throws {
    for _ in 0..<240 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "\(description) \(ws.notice) \(h.status) \(h.sessions.map(\.label))", code: 1)
  }
  func choose(_ query: String, _ expected: String) throws {
    let model = try #require(ws.palette)
    let row = try #require(CommandResults(ws, model: model, query: query).rows.first)
    try #require(row.title == expected)
    ws.dismiss(cancel: false)
    row.open(in: ws, query: query)
  }
  try await waitFor("ready") { h.connected && h.sessions.count == 2 }
  ws.perform("session.switch")
  try choose("srce", "source")
  let tab = try #require(h.tab)
  let block = try #require(tab.focused)
  #expect(h.session?.label == "source")
  ws.perform("client.palette.toggle")
  try choose("move tab to session", "Move Tab to Session…")
  try choose("dst", "destination")
  try await waitFor("transfer") {
    h.session?.label == "destination" && h.tab?.id == tab.id && h.block?.id == block.id
      && h.sessions.first(where: { $0.label == "source" })?.tabs.isEmpty == true
  }
  ws.perform("session.switch")
  try choose("new-project", "New Session “new-project”")
  try await waitFor("named session") { h.session?.label == "new-project" && h.block != nil }
  ws.perform("session.switch")
  try choose("source", "source")
  try await waitFor("open an empty session") { h.session?.label == "source" && h.block != nil }
  ws.perform("session.switch")
  try choose("destination", "destination")
  #expect(h.tab?.id == tab.id && h.block?.id == block.id)
  ws.perform("session.switch")
  ws.palette?.text = "second-project"
  #expect(try ws.handle(activityKey("n", 45, [.command])))
  try await waitFor("keyboard creation") { h.session?.label == "second-project" && h.block != nil }
  #expect(ws.palette == nil)
}
