import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

// Mount each of four independent native views at the same time, as in a
// split tab. A bridge-only test would miss serial per-surface subscriptions.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_SPLIT_ADDRESS"] != nil))
@MainActor func remoteSplitSwitch() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let h = Saurus.Host("splits", "Lab", try #require(env["SAURUS_SPLIT_ADDRESS"]))
  ws.hosts.append(h)
  ws.updateAppearance()
  defer { ws.stop() }
  func waitFor(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<700 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 960, height: 560),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  defer { window.orderOut(nil) }
  let start = ContinuousClock.now
  ws.connect(h)
  try await waitFor("connect") { h.connected && h.sessions.count == 2 }
  print("Split host connected in \(start.duration(to: .now))")
  var firstViews = [ObjectIdentifier]()
  var firstIDs = [String]()
  for (turn, name) in ["first", "second", "first"].enumerated() {
    let tab = try #require(h.sessions.first { $0.label == name }?.tab)
    try #require(tab.blocks.count == 4)
    let start = ContinuousClock.now
    ws.select(h, tab)
    let paneIDs = tab.blocks.map(\.id)
    let surfaces = try paneIDs.map { id in try #require(h.surfaces[id]) }
    let content = NSHostingView(
      rootView: Grid(horizontalSpacing: 0, verticalSpacing: 0) {
        ForEach(0..<2) { y in
          GridRow {
            ForEach(0..<2) { x in
              let i = 2 * y + x
              let surface = surfaces[i]
              TerminalSurfaceView(context: surface.state)
                .frame(width: 480, height: 280)
                .onReceive(surface.state.$surfaceSize.compactMap { $0 }) { size in
                  if size.columns > 1 && size.rows > 1 { h.attached(paneIDs[i], surface) }
                }
            }
          }
        }
      })
    window.contentView = content
    window.orderBack(nil)
    content.layoutSubtreeIfNeeded()
    func screens() -> [String] { surfaces.map { $0.session.readViewportText() ?? "" } }
    try await waitFor("split replay \(name)") {
      surfaces.allSatisfy { $0.state.attachedPlatformView?.window === window }
        && screens().allSatisfy { $0.contains("\(name)-pane-") }
    }
    print("Split switch \(turn) all four in \(start.duration(to: .now))")
    let views = surfaces.compactMap { $0.state.attachedPlatformView.map(ObjectIdentifier.init) }
    if turn == 0 {
      firstIDs = paneIDs
      firstViews = views
    } else if turn == 1 {
      for (i, id) in firstIDs.enumerated() {
        let inactive = try #require(h.surfaces[id])
        #expect(inactive.state.attachedPlatformView?.window == nil)
        #expect(!inactive.output.enabled)
        h.terminal("write", ["data": "background-\(i)"], block: id)
      }
      try await waitFor("live background panes") {
        firstIDs.enumerated().allSatisfy { i, id in
          h.surfaces[id]?.session.readViewportText()?.contains("background-\(i)") == true
        }
      }
    } else {
      #expect(views == firstViews)
      for (i, text) in screens().enumerated() {
        #expect(text.components(separatedBy: "background-\(i)").count == 2)
      }
    }
    for (i, surface) in surfaces.enumerated() {
      #expect(surface.state.paste(text: "typed-\(turn)-\(i)"))
    }
    try await waitFor("echo \(name)") {
      screens().enumerated().allSatisfy { $0.element.contains("typed-\(turn)-\($0.offset)") }
    }
    let text = screens().joined()
    for i in 0..<4 {
      #expect(text.components(separatedBy: "\(name)-pane-\(i)").count == 2)
      #expect(text.components(separatedBy: "typed-\(turn)-\(i)").count == 2)
    }
    if turn == 2 { #expect(text.components(separatedBy: "typed-0-").count == 5) }
    #expect(ws.notice.isEmpty)
  }
  // A disconnect must drop both sets of panes. Select the non-default
  // session to catch silent fallback.
  let second = try #require(h.sessions.first { $0.label == "second" })
  ws.select(h, try #require(second.tab))
  try await waitFor("focus before reconnect") { h.pendingTabFocus == nil }
  h.detach("Reconnect test")
  #expect(h.surfaces.isEmpty && h.previousRemoteTab == nil)
  let reconnect = ContinuousClock.now
  ws.connect(h)
  try await waitFor("reconnect") { h.connected && h.sessions.count == 2 }
  #expect(h.active == second.id)
  print("Split reconnect in \(reconnect.duration(to: .now))")
}

// scripts/check_remote_latency.py keeps a narrower owner attached to this PTY.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REFLOW_ADDRESS"] != nil))
@MainActor func remotePromptAfterReflow() async throws {
  try await checkRemoteScreen(address: "SAURUS_REFLOW_ADDRESS", fullScreen: false)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REDRAW_ADDRESS"] != nil))
@MainActor func remoteFullScreenRedraw() async throws {
  try await checkRemoteScreen(address: "SAURUS_REDRAW_ADDRESS", fullScreen: true)
}

@MainActor private func checkRemoteScreen(address: String, fullScreen: Bool) async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let h = Host("reflow", "Lab", try #require(env[address]))
  ws.size = 16
  ws.updateAppearance()
  ws.hosts.append(h)
  ws.connect(h)
  defer { ws.stop() }

  func waitFor(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<500 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  try await waitFor("connect") { h.connected && h.session?.tab != nil }
  let start = ContinuousClock.now
  let tab = try #require(h.session?.tab)
  let split = env["SAURUS_SPLIT_TUI"]
  let block: Block
  if let split {
    let other = try #require(tab.blocks.first { $0.id != split })
    ws.select(h, tab, block: other.id)
    block = try #require(tab.blocks.first { $0.id == split })
  } else {
    ws.select(h, tab)
    block = try #require(ws.block)
  }
  let surface = try #require(h.surfaces[block.id])
  let frame = fullScreen ? CGSize(width: 1016, height: 640) : CGSize(width: 1400, height: 850)
  let window = NSWindow(
    contentRect: CGRect(origin: .zero, size: frame),
    styleMask: .borderless, backing: .buffered, defer: false)
  let content = NSHostingView(
    rootView: TerminalSurfaceView(context: surface.state)
      .frame(width: frame.width, height: frame.height)
      .onReceive(surface.state.$surfaceSize.compactMap { $0 }) { size in
        if size.columns > 1 && size.rows > 1 { h.attached(block.id, surface) }
      })
  window.contentView = content
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  content.layoutSubtreeIfNeeded()
  func screen() -> String { surface.session.readViewportText() ?? "" }
  if fullScreen {
    if env["SAURUS_LATE_TUI"] == "1" {
      try await waitFor("shell") { screen().contains("ready") }
      try #require(surface.state.paste(text: "g"))
    }
    try await waitFor("table") { screen().contains("TABLE") }
    if split != nil {
      try #require(ws.block?.id != block.id)
      try #require(surface.state.paste(text: "b"))
      try await waitFor("still background") { screen().contains("BACKGROUND 143") }
      // Same path as selecting an already visible pane via the palette.
      ws.select(h, try #require(h.tab), block: block.id)
      try #require(h.surfaces[block.id] === surface)
    }
    let replay = start.duration(to: .now)
    let grid = try #require(surface.state.surfaceSize)
    let columns = Int(grid.columns)
    let rows = Int(grid.rows)
    #expect(columns < 143 && rows < 36)
    let scroll = ContinuousClock.now
    #expect(surface.state.paste(text: "s"))
    try await waitFor("scroll") { screen().contains("DONE") }
    let elapsed = scroll.duration(to: .now)
    let lines = screen().components(separatedBy: "\n").map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    print("Full screen \(columns)x\(rows) selection to grid \(replay), 20 scrolls \(elapsed)")
    #expect(lines.count == rows)
    #expect(lines.first == "TABLE \(columns)x\(rows)")
    #expect(lines.last == "DONE")
    for row in 1..<(rows - 1) {
      try #require(lines[row] == "item \(row + 20)" + String(repeating: ".", count: columns - 7))
    }
    #expect(surface.state.paste(text: "q"))
    try await waitFor("return") { screen().contains("primary>exit") }
    #expect(!screen().contains("item "))
    #expect(ws.notice.isEmpty)
    return
  }
  try await waitFor("replay") { screen().contains("user@server:~/play$") }
  let grid = try #require(surface.state.surfaceSize)
  #expect(grid.columns > 100)
  #expect(grid.rows > 15)
  #expect(surface.state.paste(text: "l"))
  #expect(surface.state.paste(text: "s"))
  try await waitFor("echo") { screen().contains("ls") }
  let rows = screen().components(separatedBy: "\n")
  #expect(rows.firstIndex { $0.contains("user@server:~/play$ ls") } == 7)
  // Resize the local grid while a different client retains control of the
  // PTY. Keys and the next prompt must land on consecutive rendered rows.
  ws.size = 18
  ws.updateAppearance()
  try await waitFor("grid resize") {
    guard let resized = surface.state.surfaceSize else { return false }
    return resized.columns != grid.columns && resized.columns > 100
  }
  #expect(surface.state.sendKey(.enter))
  try await waitFor("second prompt") { screen().contains("next$") }
  #expect(surface.state.paste(text: "ls"))
  try await waitFor("second echo") { screen().contains("next$ ls") }
  let after = screen().components(separatedBy: "\n")
  let first = try #require(after.firstIndex { $0.contains("user@server:~/play$ ls") })
  let last = try #require(after.firstIndex { $0.contains("next$ ls") })
  try #require(last > first)
  let rendered = after[first...last].map { $0.trimmingCharacters(in: .whitespaces) }
  if env["SAURUS_BASH_REFLOW"] == "1" {
    // The parent test compares these exact rows with both the PTY bytes
    // and the server grid, including any diagnostics printed by the shell.
    let encoded = try JSONEncoder().encode(rendered)
    print("Bash rows " + String(decoding: encoded, as: UTF8.self))
  } else {
    #expect(rendered == ["user@server:~/play$ ls", "next$ ls"])
  }
  #expect(!ws.notice.contains("cell pixel metrics"))
}
