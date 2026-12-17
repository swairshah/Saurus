import AppKit
import SwiftUI
import Testing

@testable import Saurus

private func oneProgram(
  _ program: String, _ state: String = "", exit: Int? = nil, message: String = ""
) -> Session {
  let block: Object = [
    "block_id": "job", "session_id": "other", "window_id": "running", "program": program,
    "state": state, "message": message, "exited": exit != nil, "exit_code": exit ?? 0,
  ]
  return Session([
    "session_id": "other", "active_window_id": "running",
    "windows": [
      [
        "window_id": "running", "focused_block_id": "job",
        "layers": [["layer_id": "l", "blocks": [block]]],
      ]
    ],
  ])
}

@MainActor
private func publish(_ ws: Workspace, _ job: Session?, exits: Set<String> = []) {
  let h = ws.local
  let old = h.sessions
  h.sessions = [activitySession()] + [job].compactMap { $0 }
  ws.activityChanges(old, h, successfulExits: exits)
}

@Test @MainActor func completionToneAndAcknowledgement() throws {
  let ws = activityFixture()
  let sound = try #require(ActivitySound.success)
  #expect(abs(sound.duration - 0.6) < 0.002)
  var sounds = [String]()
  ws.playActivitySound = { sounds.append("\($0) \($1)") }
  publish(ws, oneProgram("pi", "working"))
  publish(ws, oneProgram("pi", "done"))
  let tab = try #require(ws.local.sessions.last?.tab)
  #expect(sounds == ["success 0.5"])
  #expect(ws.tabIndicator(ws.local, tab) == .program("done"))
  #expect(ws.trailingActivity(ws.local, tab) == nil)
  ws.prefs["status.done.tabs"] = "false"
  #expect(ws.tabIndicator(ws.local, tab) == nil)
  ws.prefs["status.done.tabs"] = "true"
  ws.prefs["notifications.activity.tab_activity"] = "false"
  #expect(ws.tabIndicator(ws.local, tab) == nil)
  ws.prefs["notifications.activity.tab_activity"] = "true"
  ws.select(ws.local, tab)
  #expect(ws.tabIndicator(ws.local, tab) == nil)
  publish(ws, oneProgram("pi", "done", message: "updated"))
  publish(ws, oneProgram("zsh"))
  #expect(!ws.tabUnread(ws.local, tab))
  #expect(sounds.count == 1)
  ws.prefs["status.done.sound_name"] = "tap"
  ws.prefs["notifications.activity.sound_volume"] = "24"
  publish(ws, oneProgram("codex", "working"))
  publish(ws, oneProgram("codex", "idle"))
  #expect(sounds == ["success 0.5", "tap 0.24"])
  let idle = try #require(ws.local.sessions.last?.tab)
  #expect(ws.trailingActivity(ws.local, idle) == nil)
  ws.acknowledgeCurrentActivity()
  #expect(!ws.tabUnread(ws.local, tab))
  ws.markPane(ws.local, "job")
  ws.acknowledgeCurrentActivity()
  #expect(ws.tabIndicator(ws.local, tab) == .manual)
}

@Test @MainActor func completionDoesNotReplayOrAnnounceManualClose() throws {
  let ws = activityFixture()
  var sounds = [String]()
  ws.playActivitySound = { name, _ in sounds.append(name) }
  publish(ws, oneProgram("pi", "working"))
  ws.local.connected = false
  publish(ws, oneProgram("pi", "done"))
  ws.local.connected = true
  publish(ws, oneProgram("zsh"))
  publish(ws, nil)
  publish(ws, oneProgram("zsh"))
  publish(ws, nil)
  publish(ws, oneProgram("zsh"))
  publish(ws, oneProgram("zsh", exit: 1))
  #expect(sounds.isEmpty && ws.unreadPanes.isEmpty)
  publish(ws, oneProgram("zsh"))
  publish(ws, oneProgram("zsh", exit: 0))
  #expect(sounds == ["success"])
  publish(ws, nil, exits: ["job"])
  #expect(sounds.count == 1 && ws.unreadPanes.isEmpty)
  publish(ws, oneProgram("zsh"))
  publish(ws, nil, exits: ["job"])
  #expect(sounds.count == 2 && ws.unreadPanes.isEmpty)
  publish(ws, oneProgram("claude"))
  publish(ws, oneProgram("zsh"))
  #expect(sounds.count == 3 && ws.unreadPanes.count == 1)
  publish(ws, oneProgram("pi", "working"))
  #expect(ws.unreadPanes.isEmpty)
  ws.mutedByHost[ws.local.id, default: []].insert("running")
  publish(ws, oneProgram("pi", "done"))
  publish(ws, nil, exits: ["job"])
  #expect(sounds.count == 3 && ws.unreadPanes.isEmpty)
  for setting in ["notifications.activity.sounds", "status.done.sound", "status.done.enabled"] {
    ws.prefs = [setting: "false"]
    publish(ws, oneProgram("pi", "working"))
    publish(ws, oneProgram("pi", "done"))
    #expect(sounds.count == 3)
    publish(ws, nil)
  }
}

@Test func completionUsesStatusOwnerBetweenForegroundSamples() {
  let shell = Block(["program": "zsh", "pid": 42])
  let reported = Block(["program": "zsh", "app": "codex", "state": "working", "status_pid": 42])
  let agent = Block(["program": "zsh", "app": "codex", "state": "working", "status_pid": 91])
  #expect(!shell.finishes(reported))
  #expect(shell.finishes(agent))
  let nested = Block(["program": "zsh", "pid": 42, "foreground": ["name": "bash", "pid": 91]])
  #expect(!nested.finishes(agent))
  let cleared = Block(["program": "zsh", "pid": 42, "work_started": "turn"])
  #expect(cleared.finishes(reported))
  #expect(!cleared.finishes(cleared))
}

@Test @MainActor func completionSettingsReachOtherWindows() throws {
  let saved = UserDefaults.standard.object(forKey: "preferences")
  defer { UserDefaults.standard.set(saved, forKey: "preferences") }
  let settings = activityFixture()
  let other = activityFixture()
  AppPresence.shared.register(other)
  var sounds = [String]()
  other.playActivitySound = { name, _ in sounds.append(name) }
  publish(other, oneProgram("pi", "working"))
  settings.setActivity("done", ["sound": false, "tabs": false])
  publish(other, oneProgram("pi", "done"))
  let tab = try #require(other.local.sessions.last?.tab)
  #expect(sounds.isEmpty)
  #expect(other.tabIndicator(other.local, tab) == nil)
  settings.perform("client.setting.notifications.activity.status_done", [
    "sound": true, "sound_name": "tap", "tabs": true,
  ])
  #expect(other.tabIndicator(other.local, tab) == .program("done"))
  #expect(sounds.isEmpty)
  publish(other, oneProgram("pi", "working"))
  publish(other, oneProgram("pi", "done"))
  #expect(sounds == ["tap"])
}

@Test @MainActor func completionSplitPreservesOtherStates() throws {
  let ws = activityFixture()
  let h = ws.local
  let old = h.sessions
  h.sessions = [activitySession(["", "done", "blocked", "idle"])]
  ws.activityChanges(old, h)
  let tab = try #require(ws.tab)
  #expect(ws.tabIndicator(h, tab) == .program("done"))
  #expect(ws.trailingActivity(ws.local, tab)?.state == "blocked")
  ws.select(h, tab, block: "review")
  #expect(ws.tabIndicator(h, tab) == .program("done"))
  ws.select(h, tab, block: "build")
  #expect(ws.tabIndicator(h, tab) == nil)
}

@Test @MainActor func completionTabRendering() throws {
  let ws = activityFixture()
  ws.prefs[SidebarGrid.key] = "13"
  ws.dayTheme = "Buttercream Diner"
  ws.nightTheme = "Charcoal Atelier"
  publish(ws, oneProgram("claude", "working"))
  publish(ws, oneProgram("claude", "done"))
  let tab = try #require(ws.local.sessions.last?.tab)
  for dark in [false, true] {
    ws.dark = dark
    let view = ImageRenderer(
      content: TabRow(ws: ws, h: ws.local, tab: tab).appearance
        .frame(width: 184).padding(8).background(ws.tabStrip)
        .environment(\.colorScheme, dark ? .dark : .light))
    view.scale = 2
    let image = try #require(view.cgImage)
    let rep = NSBitmapImageRep(cgImage: image)
    let expected = dark ? (145, 167, 189) : (102, 154, 209)
    // Compare the rendered bytes. NSColor applies a display transform to
    // colorAt even on some images that are already encoded in sRGB.
    try #require(rep.bitsPerSample == 8 && rep.samplesPerPixel == 4)
    var pixel = [Int](repeating: 0, count: 4)
    var blue = 0
    var green = 0
    for y in 0..<image.height {
      for x in 0..<image.width {
        rep.getPixel(&pixel, atX: x, y: y)
        if x < 96 && abs(pixel[0] - expected.0) <= 5
          && abs(pixel[1] - expected.1) <= 5 && abs(pixel[2] - expected.2) <= 5
        {
          blue += 1
        }
        if x > 300 && pixel[1] > pixel[0] + 76 { green += 1 }
      }
    }
    #expect(blue > 60 && green == 0)
    if let path = ProcessInfo.processInfo.environment["SAURUS_COMPLETION_PROOF"] {
      try rep.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: path + (dark ? "-dark.png" : "-light.png")))
    }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_COMPLETION_LAB"] != nil))
@MainActor func desktopCompletionEvents() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let host = Host("remote", "Completion test", try #require(env["SAURUS_COMPLETION_LAB"]))
  let ws = Workspace(helperURL: helper)
  ws.hosts = [host]
  ws.host = host
  ws.prefs = [:]
  var tones = [String]()
  ws.playActivitySound = { name, volume in
    tones.append(name)
    if env["SAURUS_AUDIBLE_COMPLETION"] == "1" && tones.count == 1 {
      ActivitySound.play(name, volume: volume)
    }
  }
  ws.connect(host)
  defer { ws.stop() }
  func waitFor(_ title: String, _ satisfied: () -> Bool) async throws {
    for _ in 0..<200 {
      if satisfied() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "\(title) \(host.status) \(tones) \(host.sessions.map(\.label))", code: 1)
  }
  func tab(_ name: String) -> Saurus.Tab? { host.sessions.first { $0.label == name }?.tabs.first }
  try await waitFor("opening terminals") {
    host.connected && tab("agent")?.focused?.state == "working" && tab("job") != nil
      && tab("main") != nil
  }
  let home = try #require(tab("main"))
  let agent = try #require(tab("agent")?.focused?.id)
  let job = try #require(tab("job")?.focused?.id)
  ws.select(host, home)
  #expect(tones.isEmpty)
  host.terminal("write", ["data": "finish\r"], block: agent)
  try await waitFor("agent completion") { tab("agent")?.focused?.state == "done" }
  if env["SAURUS_AUDIBLE_COMPLETION"] == "1" {
    #expect(ActivitySound.success?.isPlaying == true)
    try await Task.sleep(for: .milliseconds(700))
  }
  let done = try #require(tab("agent"))
  let updated = try #require(done.focused?.statusUpdatedAt)
  #expect(abs(updated.timeIntervalSinceNow) < 60)
  #expect(tones == ["success"])
  #expect(ws.tabIndicator(host, done) == .program("done"))
  #expect(ws.trailingActivity(host, done) == nil)
  ws.select(host, done)
  #expect(!ws.tabUnread(host, done))
  ws.select(host, home)
  // A repeated report can change fields without starting a new task.
  host.terminal("write", ["data": "repeat\r"], block: agent)
  try await waitFor("updated report") { tab("agent")?.focused?.message == "updated" }
  #expect(tab("agent")?.focused?.progress == nil)
  #expect(tones == ["success"])
  #expect(!ws.tabUnread(host, done))
  // Each pair of OSC reports arrives in a single PTY write. The public
  // bridge may coalesce both into one refresh of the pane.
  for (i, state) in ["done", "idle"].enumerated() {
    host.terminal("write", ["data": state + "\r"], block: agent)
    try await waitFor("short job \(state)") {
      tab("agent")?.focused?.state == state && tones.count >= i + 2
    }
    let finished = try #require(tab("agent"))
    #expect(tones == Array(repeating: "success", count: i + 2))
    #expect(ws.tabIndicator(host, finished) == .program("done"))
    #expect(ws.trailingActivity(host, finished) == nil)
    ws.select(host, finished)
    #expect(!ws.tabUnread(host, finished))
    ws.select(host, home)
  }
  // Distinguish a cancelled status on a persistent shell from an actual
  // foreground agent returning to the shell.
  host.terminal("write", ["data": "start\r"], block: agent)
  try await waitFor("working in shell") { tab("agent")?.focused?.state == "working" }
  host.terminal("write", ["data": "cancel\r"], block: agent)
  try await waitFor("clear without completion") { tab("agent")?.focused?.title == "cancel" }
  #expect(tones.count == 3)
  #expect(!ws.tabUnread(host, done))
  // The title is a barrier after a working, final, clear triple in one write.
  for (i, command) in ["clear-done", "clear-idle"].enumerated() {
    host.terminal("write", ["data": command + "\r"], block: agent)
    try await waitFor(command) { tab("agent")?.focused?.title == command }
    let finished = try #require(tab("agent"))
    #expect(finished.focused?.state == "")
    #expect(tones == Array(repeating: "success", count: i + 4))
    #expect(ws.tabIndicator(host, finished) == .program("done"))
    #expect(ws.trailingActivity(host, finished) == nil)
    ws.select(host, finished)
    #expect(!ws.tabUnread(host, finished))
    ws.select(host, home)
  }
  host.terminal("write", ["data": "exit\r"], block: agent)
  try await waitFor("agent exit") { !host.hasPane(agent) }
  #expect(tones.count == 5)
  host.terminal("write", ["data": "exit\r"], block: job)
  try await waitFor("successful terminal exit") { !host.hasPane(job) }
  #expect(tones == Array(repeating: "success", count: 6))
  #expect(ws.unreadPanes.isEmpty)
}
