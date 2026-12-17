import AppKit
import SwiftUI
import Testing

@testable import Saurus

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_INBOX_LOCAL"] != nil))
@MainActor func desktopAgentInbox() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let suite = "local.saurus.inbox." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let profile = HostPreferences(defaults)
  let endpoint = try #require(env["SAURUS_INBOX_REMOTE"])
  profile.macHosts = [["id": "lab", "label": "Project", "endpoints": [endpoint]]]
  let ws = Workspace(hostPreferences: profile,
                     helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.local.address = try #require(env["SAURUS_INBOX_LOCAL"])
  ws.prefs = ["general.client.remote_control": "false"]
  ws.shortcutEdits = []
  ws.shortcutOverrides = [:]
  let window = NSWindow(
    contentRect: CGRect(x: -8000, y: -8000, width: 960, height: 560),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = NSHostingView(rootView: RemoteTabsView(ws: ws).frame(width: 960, height: 560))
  window.orderBack(nil)
  ws.start()
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func waitFor(_ label: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(label) \(ws.host.label) \(ws.notice) \(ws.local.configError)", code: 1)
  }
  try await waitFor("host list") {
    ws.hosts.count == 2 && ws.hosts.allSatisfy { $0.connected && $0.session?.tabs.count == 3 }
  }
  for h in ws.hosts {
    let agent = try #require(env[h === ws.local ? "SAURUS_AGENT_LOCAL" : "SAURUS_AGENT_REMOTE"])
    let target = try #require(h.tabContaining(agent))
    try #require(target.blocks.count == 2 && target.focused?.id != agent)
    let other = try #require(h.session?.tabs.first)
    let moved = try #require(h.session?.tabs.last)
    try #require(other.id != target.id && moved.id != target.id)
    for destination in [target, moved] {
      ws.select(h, other)
      try await waitFor("starting tab") { ws.tab?.id == other.id && h.terminalLaunch == nil }
      let action = try #require(ws.choices().first { $0.id == "agent_inbox" })
      action.run()
      try await waitFor("agent picker") { ws.palette?.title == "Agents needing attention" }
      if destination.id == moved.id {
        h.call("session.move_block", [
          "block_id": agent, "anchor_block_id": moved.focus, "direction": "horizontal",
          "ratio": 0.5, "side": "after",
        ])
        try await waitFor("transfer agent") { h.tabContaining(agent)?.id == moved.id }
      }
      let row = try #require(ws.palette?.choices.first { $0.id == agent })
      #expect(row.subtitle == "Approve")
      ws.dismiss(cancel: false)
      row.run()
      try await waitFor("focus agent in \(destination.label)") {
        ws.host === h && ws.tab?.id == destination.id && ws.block?.id == agent
          && ws.surface?.attachedPlatformView?.window === window
      }
      #expect(ws.notice.isEmpty && !ws.enabled("general.client.remote_control"))
    }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_STACK_REMOTE"] != nil))
@MainActor func desktopRemoteStack() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let address = try #require(env["SAURUS_STACK_REMOTE"])
  let original = try #require(env["SAURUS_STACK_BLOCK"])
  let perHost = env["SAURUS_STACK_HOST_ACTIONS"] == "1"
  let native = env["SAURUS_STACK_NATIVE"] == "1"
  let actionPrefix = perHost && !native ? "host_stack_" : "rexstack_"
  let hintSuffix = native ? " · Project" : ""
  let suite = "local.saurus.remote.stack." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let profile = HostPreferences(defaults)
  profile.macHosts = [["id": "lab", "label": "Project", "endpoints": [address]]]
  if let empty = env["SAURUS_STACK_EMPTY"] {
    profile.macHosts += [["id": "empty", "label": "Unconfigured", "endpoints": [empty]]]
  }
  let ws = Workspace(hostPreferences: profile, helperURL: helper)
  ws.local.address = try #require(env["SAURUS_STACK_LOCAL"])
  ws.prefs = ["general.client.remote_control": "false"]
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.start()
  defer { ws.stop() }
  func waitFor(_ label: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    let state = ws.hosts.map { "\($0.label) \($0.status) \($0.configError) \($0.tab?.blocks.map(\.label) ?? [])" }
    throw NSError(domain: "\(label) \(ws.notice) \(state)", code: 1)
  }
  try await waitFor("load") {
    ws.local.config.object("actions")["rexstack_files"] != nil
      && ws.remoteServers.contains { $0.id == "lab" && $0.hasPane(original) }
  }
  let host = try #require(ws.remoteServers.first { $0.id == "lab" })
  let tab = try #require(host.tab)
  let initial = Set(tab.blocks.map(\.id))
  try #require(initial.count == 2)
  let local = try #require(ws.local.block?.id)
  func focusOriginal() async throws {
    ws.select(host, try #require(host.tab), block: original)
    try await waitFor("focus original") { host.pendingTabFocus == nil && ws.block?.id == original }
  }
  func press(_ key: String, _ code: UInt16, flags: NSEvent.ModifierFlags = []) throws {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
      characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    try #require(ws.handle(event))
  }
  func expectDisplay(_ marker: String) async throws {
    let pane = try #require(ws.block?.id)
    for _ in 0..<40 {
      var content: String?
      ws.host.terminal("format", ["trim": true], block: pane) { content = $0.text("content") }
      try await waitFor("capture \(marker)") { content != nil }
      if content?.contains(marker) == true { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    Issue.record("Missing \(marker) on \(ws.host.label)")
  }
  try await focusOriginal()
  if native {
    let names: Set<String> = ["rexstack_files", "rexstack_monitor", "rexstack_checkpoints"]
    try await waitFor("matching shortcuts") { names.isSubset(of: ws.matchingHostShortcuts) }
    ws.updateHostShortcuts(names, on: host)
    #expect(ws.shortcutDestinations.count == names.count)
  }
  for (label, key, code) in [("files", "e", UInt16(14)), ("monitor", "m", UInt16(46))] {
    let action = actionPrefix + label
    try #require(ws.shortcuts.shortcuts[action] == "cmd+p>" + key)
    func toggle() throws {
      try press("p", 35, flags: .command)
      try #require(ws.sequence.keys == ["cmd+p"])
      let hints = Dictionary(uniqueKeysWithValues: ShortcutOverlay(ws: ws).choices)
      for (letter, part) in [("e", "files"), ("m", "monitor")] {
        let id = actionPrefix + part
        let title = ws.local.config.object("actions").object(id).text("title")
        #expect(ws.showsKeyHints && title.lowercased().contains(part) && hints[letter] == title + hintSuffix)
      }
      try press(key, code)
      try #require(ws.sequence.isEmpty && !ws.showsKeyHints)
    }
    try toggle()
    try await waitFor("open \(label)") {
      ws.block?.label == label && ws.block?.exited == false && host.tab?.blocks.count == 3
    }
    let side = try #require(ws.block?.id)
    try await expectDisplay(label == "files" ? "remote-marker.md" : "CPU")
    try await focusOriginal()
    try toggle()
    try await waitFor("refocus \(label)") { ws.block?.id == side }
    #expect(host.tab?.blocks.count == 3)
    try toggle()
    try await waitFor("close \(label)") { Set(ws.tab?.blocks.map(\.id) ?? []) == initial }
    #expect(ws.host === host && ws.local.tab?.blocks.map(\.id) == [local])
    #expect(ws.notice.isEmpty)
    try await focusOriginal()
  }
  if perHost {
    // A remote action invoked from this window must be able to ask its
    // own questions without enabling requests from other clients.
    let commit = try #require(env["SAURUS_STACK_CHECKPOINT"])
    let action = "host:lab:rexstack_checkpoints"
    let checkpoint = try #require(ws.choices().first { $0.id == action })
    if !native {
      try #require(ws.changeShortcut(action, from: nil, to: "cmd+p>c") == nil)
    }
    for (choice, title) in [("show", "checkpoint"), ("now", "since")] {
      if choice == "show" {
        checkpoint.run()
      } else {
        try press("p", 35, flags: .command)
        let hints = Dictionary(uniqueKeysWithValues: ShortcutOverlay(ws: ws).choices)
        #expect(ws.showsKeyHints && hints["c"] == checkpoint.title + hintSuffix)
        #expect(hints["e"] != nil && hints["m"] != nil)
        try press("c", 8)
        try #require(ws.sequence.isEmpty && !ws.showsKeyHints)
      }
      try await waitFor("remote checkpoints (\(choice))") { ws.palette?.title == "Project · Checkpoints" }
      let row = try #require(ws.palette?.visibleChoices("Remote change").first)
      #expect(row.id == commit && row.icon == "clock")
      ws.dismiss(cancel: false)
      row.run()
      try await waitFor("remote checkpoint options") {
        ws.palette?.title == "Project · Checkpoint " + commit.prefix(7)
      }
      let option = try #require(ws.palette?.choices.first { $0.id == choice })
      ws.dismiss(cancel: false)
      option.run()
      try await waitFor("remote diff") {
        ws.block?.label == title + " " + commit.prefix(7) && ws.tab?.layers.last?.floating == true
      }
      try await expectDisplay("remote-marker.md")
      try #require(ws.sendPaneKey(["key": "q"]))
      try await waitFor("dismiss diff") { Set(ws.tab?.blocks.map(\.id) ?? []) == initial }
      try await focusOriginal()
      #expect(ws.local.tab?.blocks.map(\.id) == [local])
      #expect(!ws.enabled("general.client.remote_control"))
    }
    ws.select(ws.local, try #require(ws.local.tab), block: local)
    try await waitFor("focus local") { ws.local.pendingTabFocus == nil && ws.block?.id == local }
    try press("p", 35, flags: .command)
    try press("e", 14)
    try await waitFor("local Files") { ws.block?.label == "files" && ws.local.tab?.blocks.count == 2 }
    try await expectDisplay("local-marker.md")
    try press("p", 35, flags: .command)
    try press("e", 14)
    try await waitFor("close local Files") { ws.block?.id == local && ws.local.tab?.blocks.count == 1 }
    #expect(Set(host.tab?.blocks.map(\.id) ?? []) == initial)
    #expect(ws.notice.isEmpty)

    if native { return }
    // A host without the plugin should explain the failure. Never retry
    // on This Mac, where the same shortcut would affect a different pane.
    try await waitFor("empty host") { ws.remoteServers.contains { $0.id == "empty" && $0.tab != nil } }
    let empty = try #require(ws.remoteServers.first { $0.id == "empty" })
    ws.select(empty, try #require(empty.tab))
    try await waitFor("focus empty host") { ws.host === empty && empty.pendingTabFocus == nil }
    try press("p", 35, flags: .command)
    try press("e", 14)
    try await waitFor("missing action") { !ws.notice.isEmpty }
    #expect(ws.notice.contains("Unconfigured"))
    #expect(ws.local.tab?.blocks.map(\.id) == [local] && empty.tab?.blocks.count == 1)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REVIEW_REMOTE"] != nil))
@MainActor func desktopRemoteReview() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let original = try #require(env["SAURUS_REVIEW_SOURCE"])
  let address = try #require(env["SAURUS_REVIEW_REMOTE"])
  let prompt = try #require(env["SAURUS_REVIEW_PROMPT"])
  let suite = "local.saurus.remote.review." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let profile = HostPreferences(defaults)
  profile.macHosts = [["id": "review", "label": "Review Lab", "endpoints": [address]]]
  let ws = Workspace(hostPreferences: profile, helperURL: helper)
  ws.local.address = try #require(env["SAURUS_REVIEW_LOCAL"])
  ws.prefs = ["general.client.remote_control": "false"]
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.playActivitySound = { _, _ in }
  ws.start()
  defer { ws.stop() }

  func waitFor(_ label: String, _ condition: () -> Bool) async throws {
    for _ in 0..<500 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    let state = ws.hosts.map { "\($0.label) \($0.status) \($0.configError) \($0.tab?.blocks.map { $0.label + " " + $0.state } ?? [])" }
    throw NSError(domain: "\(label) \(ws.notice) \(state)", code: 1)
  }
  func press(_ key: String, _ code: UInt16, flags: NSEvent.ModifierFlags = []) throws {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
      characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    try #require(ws.handle(event))
  }

  let name = "rexstack_claude"
  try await waitFor("load actions") {
    ws.local.config.object("actions")[name] != nil && ws.remoteServers.contains {
      $0.hasPane(original) && $0.config.object("actions")[name] != nil
    }
  }
  let host = try #require(ws.remoteServers.first { $0.hasPane(original) })
  let local = try #require(ws.local.block?.id)
  ws.select(host, try #require(host.tab), block: original)
  try await waitFor("focus") { ws.block?.id == original && host.pendingTabFocus == nil }
  try #require(ws.matchingHostShortcuts.contains(name))
  ws.updateHostShortcuts([name], on: host)
  try press("p", 35, flags: .command)
  let hints = Dictionary(uniqueKeysWithValues: ShortcutOverlay(ws: ws).choices)
  try #require(hints["a"]?.contains("Review Lab") == true)
  try press("a", 0)
  try await waitFor("Claude split") {
    ws.block?.label == "claude" && ws.block?.state == "idle" && host.tab?.blocks.count == 2
  }
  let agent = try #require(ws.block?.id)
  host.terminal("write", ["data": prompt], block: agent)
  try await Task.sleep(for: .milliseconds(180))
  try #require(ws.sendPaneKey(["key": "enter", "block_id": agent]))
  try await waitFor("floating review") {
    ws.block?.label.contains("example-one.md") == true && ws.tab?.layers.last?.floating == true
  }
  let review = try #require(ws.block?.id)
  var diff = ""
  for _ in 0..<30 {
    host.terminal("format", ["trim": true], block: review) { diff = $0.text("content") }
    try await Task.sleep(for: .milliseconds(180))
    if diff.contains("y accept") { break }
  }
  try #require(diff.contains("y accept") && diff.contains("+ hello one"))
  // The plugin ignores the first 400 ms of input to prevent stray approvals.
  try await Task.sleep(for: .milliseconds(500))
  try #require(ws.block?.id == review)
  try #require(ws.sendPaneKey(["key": "y", "block_id": review]))
  try await waitFor("approve and return") {
    ws.block?.id == agent && ws.tab?.layers.count == 1 && ws.block?.state == "done"
  }
  #expect(ws.local.tab?.blocks.map(\.id) == [local])
  #expect(ws.notice.isEmpty)
}
