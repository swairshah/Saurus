import AppKit
import Testing

@testable import Saurus

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_STACK_REMOTE"] != nil))
@MainActor func desktopRemoteStack() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let address = try #require(env["SAURUS_STACK_REMOTE"])
  let original = try #require(env["SAURUS_STACK_BLOCK"])
  let suite = "local.saurus.remote.stack." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let profile = HostPreferences(defaults)
  profile.macHosts = [["id": "lab", "label": "Project", "endpoints": [address]]]
  let ws = Workspace(hostPreferences: profile, helperURL: helper)
  ws.local.address = try #require(env["SAURUS_STACK_LOCAL"])
  ws.prefs = [:]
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
      && ws.remoteServers.first?.hasPane(original) == true
  }
  let host = try #require(ws.remoteServers.first)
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
  try await focusOriginal()
  for (label, key, code) in [("files", "e", UInt16(14)), ("monitor", "m", UInt16(46))] {
    func toggle() throws {
      try press("p", 35, flags: .command)
      try #require(ws.sequence.keys == ["cmd+p"])
      try press(key, code)
      try #require(ws.sequence.isEmpty)
    }
    try toggle()
    try await waitFor("open \(label)") {
      ws.block?.label == label && ws.block?.exited == false && host.tab?.blocks.count == 3
    }
    let side = try #require(ws.block?.id)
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
}
