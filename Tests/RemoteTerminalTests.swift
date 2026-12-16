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
  #expect(h.surfaces.isEmpty && h.parkedTabs.isEmpty && h.visibleTabAddress == nil)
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

private struct RemoteTabsView: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    if let tab = ws.tab { LayoutView(ws: ws, tab: tab) }
  }
}

// Use the same SwiftUI content and AppKit window throughout. A sibling tab
// has no native view or measured size until its first visit.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_FIRST_VISIT"] != nil))
@MainActor func firstRemoteTabVisit() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let h = Host("tabs", "Lab", try #require(env["SAURUS_FIRST_VISIT"]))
  ws.hosts.append(h)
  ws.updateAppearance()
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 960, height: 560),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = NSHostingView(rootView: RemoteTabsView(ws: ws).frame(width: 960, height: 560))
  window.orderBack(nil)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func waitFor(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<1000 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  ws.connect(h)
  try await waitFor("connect") { h.connected && h.session?.tabs.count == 4 }
  let tabs = try #require(h.session?.tabs)
  for i in [3, 0, 1, 2] {
    let id = try #require(tabs[i].focused?.id)
    #expect(h.surfaces[id] == nil)
    let start = ContinuousClock.now
    ws.select(h, tabs[i])
    let surface = try #require(h.surfaces[id])
    func screen() -> String { surface.session.readViewportText() ?? "" }
    do {
      try await waitFor("mounted \(i)") {
        surface.state.attachedPlatformView?.window === window && screen().contains("tab-\(i)>")
      }
    } catch {
      print("Mount failed", i, surface.state.attachedPlatformView?.window === window, surface.ready,
            h.surfaces[id] === surface, ws.block?.id == id, surface.session.pendingOutputByteCount,
            screen().prefix(140).debugDescription,
            surface.state.surface?.readScreenText()?.prefix(140).debugDescription ?? "-",
            String(describing: surface.state.surfaceSize))
      throw error
    }
    let first = start.duration(to: .now)
    try #require(surface.state.paste(text: "input-\(i)"))
    try await waitFor("echo \(i)") { screen().contains("tab-\(i)>input-\(i)") }
    print("First visit \(i) to viewport \(first), to echo \(start.duration(to: .now))")
    #expect(screen().components(separatedBy: "tab-").count == 2)
    #expect(screen().components(separatedBy: "input-").count == 2)
    #expect(ws.notice.isEmpty)
    // Allow the background connections initiated by the first mount to finish.
    if i == 3 { try await Task.sleep(for: .milliseconds(750)) }
  }
}

// Return to the oldest of several sessions. Only a live parser can show a
// background write immediately, before the next network reply.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_RETURN_ADDRESS"] != nil))
@MainActor func returnToVisitedTerminals() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  let h = Host("visits", "Lab", try #require(env["SAURUS_RETURN_ADDRESS"]))
  ws.hosts.append(h)
  ws.updateAppearance()
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 960, height: 560),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = NSHostingView(rootView: RemoteTabsView(ws: ws).frame(width: 960, height: 560))
  window.orderBack(nil)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func waitFor(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<1000 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  ws.connect(h)
  try await waitFor("connect") { h.connected && h.sessions.count == 4 }
  let tabs = h.sessions.sorted { $0.label < $1.label }.flatMap(\.tabs)
  try #require(tabs.count == 12)
  var views = [String: ObjectIdentifier]()
  for (i, tab) in tabs.enumerated() {
    let id = try #require(tab.focused?.id)
    #expect(h.surfaces[id] == nil)
    ws.select(h, tab)
    let surface = try #require(h.surfaces[id])
    try await waitFor("opening tab \(i)") {
      surface.state.attachedPlatformView?.window === window
        && surface.session.readViewportText()?.contains("tab-\(i)>") == true
    }
    views[id] = surface.state.attachedPlatformView.map(ObjectIdentifier.init)
  }
  let visits = [0, 4, 8, 1]
  var receipts = 0
  for i in visits {
    let id = try #require(tabs[i].focused?.id)
    h.terminal("write", ["data": "hidden-\(i)"], block: id) { _ in receipts += 1 }
  }
  try await waitFor("background writes") { receipts == visits.count }
  try await Task.sleep(for: .milliseconds(240))
  print("Visited views \(h.surfaces.count) of \(tabs.count)")
  for i in visits {
    let id = try #require(tabs[i].focused?.id)
    #expect(h.surfaces[id]?.output.enabled == false)
    #expect(h.surfaces[id]?.session.readViewportText()?.contains("hidden-\(i)") == true)
    ws.closeItem(h, tab: tabs[i].id)
    try #require(ws.pendingClose?.programs.map(\.reason) == ["New output"])
    ws.cancelClose()
    let start = ContinuousClock.now
    ws.select(h, tabs[i])
    let surface = try #require(h.surfaces[id])
    func screen() -> String { surface.session.readViewportText() ?? "" }
    try await waitFor("return \(i)") {
      surface.state.attachedPlatformView?.window === window && screen().contains("hidden-\(i)")
    }
    let visible = start.duration(to: .now)
    #expect(!h.unseenOutput.contains(id))
    #expect(surface.state.attachedPlatformView.map(ObjectIdentifier.init) == views[id])
    try #require(surface.state.paste(text: "typed-\(i)"))
    try await waitFor("echo \(i)") { screen().contains("tab-\(i)>hidden-\(i)typed-\(i)") }
    print("Visited tab \(i) to viewport \(visible), to echo \(start.duration(to: .now))")
    #expect(screen().components(separatedBy: "hidden-").count == 2)
    #expect(screen().components(separatedBy: "typed-").count == 2)
    #expect(h.surfaces.values.filter { $0.output.enabled }.count == 1)
  }
  let selected = try #require(ws.block?.id)
  let moved = try #require(tabs[0].focused?.id)
  var opened: WindowTarget?
  ws.openWorkspaceWindow = { opened = $0 }
  ws.moveToNewWindow(h, tabs[0].id)
  #expect(opened?.tab == tabs[0].id && opened?.host == h.id)
  #expect(h.surfaces[moved] == nil && h.surfaces.count == 11)
  let closed = try #require(tabs[4].focused?.id)
  ws.closeItem(h, tab: tabs[4].id)
  try await waitFor("close hidden tab") { !h.hasPane(closed) && h.surfaces[closed] == nil }
  #expect(h.surfaces.count == 10 && ws.block?.id == selected)

  // Exercise the same eviction path as a macOS memory warning, without
  // putting any other application under pressure.
  h.releaseParkedTabs()
  ws.refresh()
  #expect(h.parkedTabs.isEmpty && Set(h.surfaces.keys) == [selected])
  let cold = try #require(tabs[8].focused?.id)
  ws.select(h, tabs[8])
  try await waitFor("recover evicted pane") {
    h.surfaces[cold]?.session.readViewportText()?.contains("tab-8>hidden-8typed-8") == true
  }
  #expect(h.surfaces[cold]?.state.paste(text: "after-release") == true)
  try await waitFor("input after release") {
    h.surfaces[cold]?.session.readViewportText()?.contains("typed-8after-release") == true
  }

  // A noisy agent on another session should finish without streaming its
  // entire log. Its status comes from the control channel, even after the
  // data channel pauses. Reuse the original view and race input with replay.
  var tones = [String]()
  ws.playActivitySound = { name, _ in tones.append(name) }
  ws.prefs["notifications.activity.system_notifications"] = "false"
  let agent = try #require(h.surfaces[cold])
  func log() -> String { agent.session.readViewportText() ?? "" }
  func job() -> Saurus.Tab? { h.sessions.flatMap(\.tabs).first { $0.focused?.id == cold } }
  ws.select(h, tabs[1])
  try await waitFor("foreground before log") { h.surfaces[selected]?.output.enabled == true }
  h.terminal("write", ["data": "\u{1b}]7501;state=working:app=codex\u{7}"], block: cold)
  try await waitFor("working") { job()?.focused?.state == "working" }
  let burst = String(repeating: "logging in another session\r\n", count: 1024)
  h.terminal("write", ["data": burst + "LOG-END\u{1b}]7501;state=done:app=codex\u{7}"], block: cold)
  try await waitFor("background completion") { job()?.focused?.state == "done" }
  let done = try #require(job())
  #expect(tones == ["success"])
  #expect(ws.tabIndicator(h, done) == .program("done"))
  #expect(ws.trailingActivity(h, done) == nil)
  h.subscribeReadyPanes()
  try await Task.sleep(for: .milliseconds(300))
  #expect(!log().contains("LOG-END"))
  let resumed = ContinuousClock.now
  ws.select(h, done)
  #expect(h.surfaces[cold] === agent)
  #expect(!ws.tabUnread(h, done))
  try #require(agent.state.paste(text: "-NEXT"))
  try await waitFor("last line of completed job") { log().contains("LOG-END") }
  let fresh = resumed.duration(to: .now)
  try await waitFor("resumed terminal") { log().contains("LOG-END-NEXT") }
  print("Visited busy pane to fresh viewport \(fresh), to echo \(resumed.duration(to: .now))")
  #expect(log().components(separatedBy: "LOG-END").count == 2)
  #expect(log().components(separatedBy: "-NEXT").count == 2)
  #expect(tones == ["success"])
  #expect(ws.notice.isEmpty)
}

// Send physical press, repeat and release before a round trip to the
// server. Exercise the real Ghostty view, including its input method.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_EARLY_INPUT"] != nil))
@MainActor func remoteLaunchTyping() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let h = Host("launch", "Lab", try #require(env["SAURUS_EARLY_INPUT"]))
  ws.hosts = [h]
  ws.host = h
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 960, height: 560),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = NSHostingView(rootView: RemoteTabsView(ws: ws).frame(width: 960, height: 560))
  window.orderBack(nil)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func waitFor(_ step: String, _ ready: () -> Bool) async throws {
    for _ in 0..<1000 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  func key(_ type: NSEvent.EventType, repeatKey: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber,
      context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: repeatKey, keyCode: 0))
  }
  func screen() -> String {
    h.surfaces[ws.block?.id ?? ""]?.session.readViewportText() ?? ""
  }
  let connection = ContinuousClock.now
  ws.connect(h)
  try await waitFor("initial prompt") { screen().contains("lab>") }
  print("Connecting to initial prompt \(connection.duration(to: .now))")
  for action in ["client.tab.new", "pane.split.right", "session.new"] {
    let old = try #require(ws.block?.id)
    let start = ContinuousClock.now
    ws.perform(action)
    let launch = try #require(h.terminalLaunch)
    #expect(try ws.handle(key(.keyDown)))
    #expect(try ws.handle(key(.keyDown, repeatKey: true)))
    #expect(try launch.release(key(.keyUp)))
    try await waitFor(action + " prompt") {
      ws.block?.id != old && screen().contains("lab>")
    }
    let prompt = start.duration(to: .now)
    try await waitFor(action) { h.terminalLaunch == nil && screen().contains("lab>aa") }
    print("New terminal \(action) to viewport \(prompt), to echo \(start.duration(to: .now))")
    #expect(launch.pane == ws.block?.id)
  }
}
