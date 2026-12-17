import AppKit
import Testing

@testable import Saurus

// A full stderr pipe used to stop both helper types before they could finish
// the next protocol message or exit. No real connection or port is used here.
@Test @MainActor func verboseConnectionHelpers() async throws {
  let fm = FileManager.default
  let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: dir, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: dir) }
  let helper = dir.appendingPathComponent("helper")
  let script = """
    #!/bin/sh
    /usr/bin/head -c 2097152 /dev/zero | /usr/bin/tr '\\000' x >&2
    echo 'last error' >&2
    echo '{"ready":"yes"}'
    """
  try script.write(to: helper, atomically: true, encoding: .utf8)
  try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

  let bridge = Bridge("", helperURL: helper)
  defer { bridge.close() }
  var events = [String]()
  var message = ""
  try bridge.start(receive: { events.append($0.text("ready")) }, ended: {
    message = $0
    events.append("exit")
  })
  let manager = PortForwards()
  defer { manager.stopAll() }
  let ws = Workspace(helperURL: helper)
  ws.local.connected = true
  ws.local.sessions = [Session(["session_id": "session:local"])]
  manager.start(ws.local, local: 8080, remote: 9000, ws: ws)
  #expect(manager.items.count == 1)
  for _ in 0..<200 {
    if events.last == "exit" && manager.items.isEmpty { break }
    try await Task.sleep(for: .milliseconds(25))
  }
  #expect(events == ["yes", "exit"])
  #expect(message.hasSuffix("last error\n") && message.utf8.count <= 4096)
  #expect(manager.items.isEmpty)
  #expect(ws.notice.hasSuffix("last error") && ws.notice.utf8.count <= 512)
}

// A real helper sends the initial history as a single line, often split
// across hundreds of pipe reads. Check the following echo as well.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_LARGE_HISTORY"] != nil))
@MainActor func largeTerminalHistory() async throws {
  let env = ProcessInfo.processInfo.environment
  let address = try #require(env["SAURUS_LARGE_HISTORY"])
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let block = try #require(env["SAURUS_HISTORY_BLOCK"])
  let bridge = Bridge(address, helperURL: helper)
  defer { bridge.close() }
  var subscribed = false
  var replay: String?
  var echo = Data()
  var failure: String?
  try bridge.start(receive: { packet in
    if packet["error"] != nil { failure = packet.object("error").text("message") }
    if packet.text("type") == "state" { subscribed = true }
    guard packet.text("block_id") == block else { return }
    switch packet.text("type") {
    case "replay": replay = packet.text("data")
    case "output": echo.append(Data(base64Encoded: packet.text("data")) ?? Data())
    default: break
    }
  }, ended: { failure = $0 })
  func wait(_ stage: String, _ check: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while !check() {
      guard failure == nil, ContinuousClock.now < deadline else {
        throw NSError(domain: failure ?? stage, code: 1)
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }
  bridge.send("saurus.subscribe", ["label": "History check"], id: "subscribe")
  try await wait("subscription") { subscribed }
  let start = ContinuousClock.now
  bridge.send("saurus.watch", ["blocks": [block]], id: "open")
  try await wait("history") { replay != nil }
  let elapsed = start.duration(to: .now)
  let encoded = try #require(replay)
  print("History frame \(encoded.utf8.count) bytes in \(elapsed)")
  let bytes = try #require(Data(base64Encoded: encoded))
  #expect(bytes.range(of: Data("000000 0123456789abcdef".utf8)) != nil)
  #expect(bytes.range(of: Data("LASTLOG>".utf8)) != nil)
  bridge.send("block.method", ["block_id": block, "method": "write", "args": ["data": "X"]], id: "echo")
  try await wait("remote echo") { !echo.isEmpty }
  #expect(echo == Data("X".utf8))
}

@Test func bridgeLinesAcrossPipeReads() {
  let complete = ["", "α", #"{"type":"output","data":"eA=="}"#, "", "🦖", "last"]
  let packet = Data((complete.joined(separator: "\n") + "\nincomplete").utf8)
  for step in 1...packet.count {
    var lines = BridgeLines()
    var seen = [Data]()
    for i in stride(from: 0, to: packet.count, by: step) {
      lines.read(packet[i..<min(packet.count, i + step)]) { seen.append($0) }
    }
    lines.read(Data()) { seen.append($0) }
    #expect(seen == complete.map { Data($0.utf8) })
    lines.read(Data("!\n".utf8)) { seen.append($0) }
    #expect(seen.last == Data("incomplete!".utf8))
  }
}
