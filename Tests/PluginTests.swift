import AppKit
import Foundation
import Testing

@testable import Saurus

@Test func pluginPaneDiscoveryAndArguments() throws {
  let response: Object = [
    "creators": [
      [
        "name": "com.superlogical.terminal",
        "flavors": [["flavor": "com.superlogical.terminal.shell"]],
      ],
      [
        "name": "org.example.sleeping", "unavailable_reason": "plugin_crashed",
        "flavors": [["flavor": "org.example.sleeping.demo"]],
      ],
      [
        "name": "org.example.counter",
        "flavors": [
          ["flavor": "org.example.counter.default", "title": "Counter"],
          ["flavor": "org.example.unknown.spoof"],
        ],
      ],
    ] as [Object]
  ]
  let items = PluginChoice.available(in: response)
  #expect(items.map(\.id) == ["org.example.counter.default"])
  #expect(items.first?.title == "Counter")
  #expect(PluginChoice.parameters(#"{"amount":-5}"#)?["amount"] as? Int == -5)
  #expect(PluginChoice.parameters(" ")?.isEmpty == true)
  #expect(PluginChoice.parameters("[]") == nil)
  #expect(PluginChoice.parameters("{") == nil)
}

@Test func pluginBlocksNeverRequestTerminalSurfaces() {
  let block = Block([
    "creator_name": "org.example.counter", "flavor": "org.example.counter.default",
    "plugin_methods": ["add", "value"], "program": "Counter",
  ])
  #expect(block.plugin && !block.onboarding)
  #expect(block.methods == ["add", "value"])
  #expect(block.name == "Counter")
  #expect(!Block(["creator_name": "com.superlogical.terminal"]).plugin)
  #expect(!Block(["creator_name": "com.superlogical.onboarding"]).plugin)
  #expect(!Block([:]).plugin)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_DESKTOP_PLUGIN_LAB"] == "1"))
@MainActor func desktopPluginLifecycle() async throws {
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let suite = "saurus.plugin.lab." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  _ = NSApplication.shared
  let ws = Workspace(hostPreferences: HostPreferences(defaults), helperURL: helper)
  ws.start()
  defer { ws.stop() }
  func waitFor(_ description: String, _ ready: () -> Bool) async throws {
    for _ in 0..<240 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: description, code: 1)
  }
  try await waitFor("plugin workspace") { ws.host.connected && ws.host.session != nil }
  ws.openPlugin()
  try await waitFor("plugin discovery") { ws.palette?.choices.isEmpty == false }
  let choice = try #require(
    ws.palette?.choices.first(where: { $0.id == "org.example.counter.default" }))
  ws.dismiss()
  choice.run()
  let submit = try #require(ws.palette?.accept)
  ws.dismiss()
  submit(#"{"begin":35}"#)
  try await waitFor("counter tab") { ws.block?.plugin == true && ws.block?.label == "Counter" }
  let block = try #require(ws.block)
  #expect(ws.host.surfaces[block.id] == nil)
  #expect(!ws.host.watching.contains(block.id))
  #expect(block.methods.contains("add"))
  var result: Int?
  ws.host.call(
    "block.method",
    ["session_id": block.session, "block_id": block.id, "method": "add", "args": ["amount": 7]]
  ) {
    result = $0["number"] as? Int
  }
  try await waitFor("counter response") { result != nil }
  #expect(result == 42)
  ws.host.call("block.close", ["block_id": block.id, "session_id": block.session])
  try await waitFor("close plugin pane") { ws.block?.id != block.id }
}
