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
