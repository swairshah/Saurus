import AppKit
import Testing

@testable import Saurus

@Test func automaticTitlesFollowTheProgram() {
  let pane: Object = [
    "creator_name": "com.superlogical.terminal", "block_id": "block:12345678",
    "program": "zsh", "cwd": "/tmp", "label": "Block 12345678",
  ]
  let tab = Tab([
    "window_id": "window:abcdefgh", "label": "Window abcdefgh",
    "layers": [["blocks": [pane]]],
  ])
  #expect(tab.name == "zsh")
  #expect(tab.path == "/tmp")
  #expect(Block(["block_id": "a", "label": "Block 12345678"]).name == "Block 12345678")
  #expect(Block(["creator_name": "custom", "label": "shell"]).name == "shell")
  #expect(RenameTarget.issue(String(repeating: "🌿", count: 128)) == nil)
  #expect(RenameTarget.issue(String(repeating: "🌿", count: 129)) != nil)
  #expect(RenameTarget.issue("a\tb") != nil)
  #expect(RenameTarget.issue("👩‍💻") == nil)
  #expect(Palette(title: "Other", confirm: "Use").submitLabel("") == "Use")
}

@Test @MainActor func independentPaneAndTabTitles() throws {
  let ws = activityFixture()
  ws.activity = false
  let panes: [Object] = [
    ["block_id": "one", "label": "Tasks", "program": "zsh", "cwd": "/tmp/work"],
    ["block_id": "two", "label": "Editor", "program": "nvim", "title": "main.swift",
     "foreground": ["name": "nvim", "pid": 20]],
  ]
  var data: Object = [
    "window_id": "main", "focused_block_id": "one", "layers": [["blocks": panes]],
  ]
  var tab = Tab(data)
  #expect(tab.name == "zsh" && tab.path == "/tmp/work")
  #expect(ws.displayTitle(tab).text == "zsh /tmp/work")
  let tip = TabTooltip(ws, host: ws.local, tab: tab)
  #expect(tip.title == ws.displayTitle(tab))
  #expect(tip.rows.map(\.name) == ["Tasks", "Editor"])
  tab.focus = "two"
  #expect(ws.displayTitle(tab).text == "main.swift")
  let editor = try #require(tab.focused)
  #expect(ws.displayTitle(editor).text == "Editor")
  data["label"] = "Project"
  ws.local.sessions = [Session(["session_id": "work", "windows": [data]])]
  #expect(ws.displayTitle(Tab(data)).text == "Project")
  ws.filter = "editor"
  #expect(SidebarHosts(ws).sections.first?.sessions.first?.tabs.first?.id == "main")
  let plugin: Object = ["block_id": "file", "label": "Files", "creator_name": "custom"]
  let files = Tab(["layers": [["blocks": [plugin]]]])
  #expect(files.name == "Files" && ws.displayTitle(files).text == "Files")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_TITLE_LAB"] == "1"))
@MainActor func desktopTabTitles() async throws {
  let env = ProcessInfo.processInfo.environment
  _ = NSApplication.shared
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [:]
  ws.hostFilter = .all
  let h = Host("titles", "Lab", try #require(env["SAURUS_TITLE_ADDRESS"]))
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "\(label) \(h.status) \(ws.notice) \(h.sessions.map(\.label))", code: 1)
  }
  // The session list can arrive before the bridge resolves the process and
  // working directory. Compare a restored title with the running fixture.
  try await waitFor("initial cat title") {
    guard h.connected, let tabs = h.sessions.first?.tabs, tabs.count == 2,
      let pane = tabs.first?.focused else { return false }
    return !pane.metadataPending && !pane.cwd.isEmpty
      && (pane.program as NSString).lastPathComponent == "cat"
  }
  let session = try #require(h.sessions.first)
  let first = session.tabs[0]
  let second = session.tabs[1]
  let pane = try #require(first.focused)
  func original() -> Tab? { h.sessions.first?.tabs.first { $0.id == first.id } }
  func submit(_ value: String) throws {
    let prompt = try #require(ws.palette)
    ws.dismiss(cancel: false)
    prompt.accept?(value)
  }
  ws.select(h, second)
  try await waitFor("focus") { h.pendingTabFocus == nil && h.tab?.id == second.id }
  ws.perform("client.tab.rename", ["window_id": first.id])
  let prompt = try #require(ws.palette)
  #expect(prompt.text == "")
  #expect(prompt.submitLabel(" ") == "Restore Default Title")
  #expect(prompt.submitLabel("Testing") == "Rename Tab")
  #expect(prompt.submitIssue("a\nb") != nil)
  try submit("  Testing  ")
  try await waitFor("renamed") { original()?.name == "Testing" }
  #expect(original()?.path == "")
  ws.perform("pane.rename", ["block_id": pane.id, "label": "Tasks"])
  try await waitFor("pane title") { original()?.focused?.label == "Tasks" }
  ws.rename(.tab(first.id), on: h)
  #expect(ws.palette?.text == "Testing")
  try submit(" ")
  try await waitFor("restored tab") { original()?.label == "" }
  let restored = try #require(original())
  #expect(restored.name == first.name && restored.path == first.path)
  #expect(ws.displayTitle(restored) == ws.displayTitle(first))
  let renamed = try #require(restored.focused)
  #expect(ws.displayTitle(renamed).text == "Tasks")
  ws.perform("pane.rename", ["block_id": pane.id, "label": ""])
  try await waitFor("restored pane") { original()?.focused?.label == "" }
  #expect(ws.palette == nil)
  #expect(original()?.path == first.path && original()?.name == first.name)
  ws.perform("session.rename", ["label": "Custom"])
  try await waitFor("session label") { h.session?.label == "Custom" }
  ws.perform("session.rename")
  #expect(ws.palette?.submitLabel("") == "Restore Default Name")
  try submit("")
  try await waitFor("session default") { h.session?.label == session.label }
  #expect(h.tab?.id == second.id && h.tab?.label == second.label)
  ws.rename(.tab(first.id), on: h)
  h.markClosing([pane.id], pending: true)
  try submit("stale")
  h.markClosing([pane.id], pending: false)
  ws.rename(.tab(first.id), on: h)
  h.connectionGeneration += 1
  try submit("disconnected")
  h.connectionGeneration -= 1
  var reply: Object?
  h.call("saurus.state") { reply = $0 }
  try await waitFor("sync") { reply != nil }
  #expect(original()?.label == "" && h.tab?.id == second.id)
}

@Test @MainActor func preferGeneratedTitlesAcrossViews() throws {
  let ws = activityFixture()
  let pane: Object = [
    "block_id": "editor", "program": "nvim", "title": "Notes in /tmp", "cwd": "/tmp",
    "title_owner": ["name": "zsh", "pid": 20], "foreground": ["name": "nvim", "pid": 21],
    "state": "working",
  ]
  let tabData: Object = ["window_id": "workspace", "layers": [["blocks": [pane]]]]
  ws.local.sessions = [Session(["session_id": "work", "label": "Work", "windows": [tabData]])]
  let tab = try #require(ws.tab)
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled,
    backing: .buffered, defer: true)
  ws.window = window
  ws.updateTitle()
  #expect(window.title == "Notes in /tmp - Work")
  #expect(ws.displayTitle(tab).text == "Notes in /tmp")
  #expect(ProgramActivity(ws, query: "").items.first?.title == "Notes in /tmp")
  ws.prefs["terminal.titles.prefer_generated"] = "true"
  ws.updateAppearance()
  #expect(window.title == "Neovim /tmp - Work")
  #expect(ws.displayTitle(tab).text == "Neovim /tmp")
  let paneTitle = try #require(ws.block)
  #expect(ws.displayTitle(paneTitle) == ws.displayTitle(tab))
  ws.filter = "nvim /tmp"
  #expect(SidebarHosts(ws).sections.first?.sessions.first?.tabs.first?.id == tab.id)
  let row = try #require(ProgramActivity(ws, query: "nvim").items.first)
  #expect(row.title == "Neovim" && row.detail == "/tmp")
  ws.navigation("pane")
  #expect(ws.palette?.choices.first(where: { $0.id == "editor" })?.title == "Neovim /tmp")
  var active = pane
  active["title_owner"] = ["name": "nvim", "pid": 21]
  active["title"] = "Review @ main"
  #expect(ws.displayTitle(Block(active)).text == "Review @ main")
  active["title_owner"] = ["name": "nvim", "pid": 19]
  #expect(ws.displayTitle(Block(active)).name == "Neovim")
  active["title_owner"] = ["name": "-zsh", "pid": 21]
  #expect(ws.displayTitle(Block(active)).name == "Neovim")
  active["foreground"] = ["name": "zsh", "pid": 21]
  active["status_title"] = "Review needed"
  #expect(ws.displayTitle(Block(active)).name == "Review needed")
  let custom = Block(pane.merging(["label": "Manual"]) { _, new in new })
  #expect(ws.displayTitle(custom).text == "Manual")
  let customTab = Tab(tabData.merging(["label": "Custom"]) { _, new in new })
  #expect(ws.displayTitle(customTab).text == "Custom")
}

@Test @MainActor func localAndRexGeneratedProgramNames() {
  let ws = Workspace()
  ws.prefs = [:]
  let labels = [
    "python3.10": "Python", "python": "Python", "python3": "Python", "python-tools": "python-tools",
    "node": "Node", "npm": "npm", "pip": "pip", "pytest": "pytest", "pi": "Pi",
    "codex": "Codex", "claude": "Claude Code", "nvim": "Neovim", "vim": "Vim", "git": "Git",
    "ssh": "ssh", "tmux": "tmux", "zsh": "zsh", "brew": "Homebrew", "cargo": "Rust",
  ]
  for (program, expected) in labels {
    let block = Block(["program": program, "cwd": "/tmp"])
    #expect(ws.displayTitle(block) == TerminalTitle(name: expected, path: "/tmp"))
    #expect(block.program == program)
  }
  let custom = Block(["program": "python3.10", "title": "Build notes", "cwd": "/tmp"])
  #expect(ws.displayTitle(custom).text == "Build notes")
  ws.prefs["terminal.titles.prefer_generated"] = "true"
  #expect(ws.displayTitle(custom).text == "Build notes")
}
