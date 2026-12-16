import AppKit
import Testing

@testable import Saurus

@Test func forwardInputAndURLRewriting() throws {
  let bare = try #require(ForwardDestination(" 3200 "))
  #expect(bare.loopback && bare.address == "localhost:3200" && bare.local == 0)
  #expect(ForwardDestination("9080:3000") == ForwardDestination("3000", local: 9080))
  #expect(ForwardDestination("SERVER.test:8000")?.address == "server.test:8000")
  #expect(ForwardDestination("[::1]:8081")?.address == "[::1]:8081")
  #expect(ForwardDestination("http://server.test")?.port == 80)
  let link = try #require(ForwardDestination("https://[::1]/dir%2Fname/?k=a%20b&k=2#frag"))
  #expect(link.port == 443 && link.loopback)
  #expect(
    OpenDestination.parse(link.url.absoluteString, remote: true, policy: "never")
      == .forward(link.url, 443))
  #expect(
    ForwardDestination.localURL(link.url, port: 9200)?.absoluteString
      == "https://localhost:9200/dir%2Fname/?k=a%20b&k=2#frag")
  for raw in [
    "", "0", "65536", "-50", "0:3000", "80:70000", "invalid", "http://localhost:",
    "host:port", "one..two:443", "file:///tmp", "ssh://user@host:22", "http://user:pwd@host:80",
    "http://localhost:3000\n--bind", "http://:3000", "host:80:90", "a b:5000",
  ] {
    #expect(ForwardDestination(raw) == nil, "Unexpected target \(raw)")
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_FORWARD_ADDRESS"] != nil))
@MainActor func desktopForwardURLs() async throws {
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  let remote = Host("lab", "Studio", try #require(env["SAURUS_FORWARD_ADDRESS"]))
  remote.sessions = [Session(["session_id": try #require(env["SAURUS_FORWARD_SESSION"])])]
  remote.connected = true
  ws.host = remote
  let port = try #require(env["SAURUS_FORWARD_PORT"].flatMap(Int.init))
  var visits = [URL]()
  let manager = PortForwards {
    visits.append($0)
    return true
  }
  defer { manager.stopAll() }
  let first = try #require(URL(string: "http://localhost:\(port)/a%2Fb?q=secret#frag"))
  let second = try #require(URL(string: "http://127.0.0.1:\(port)/docs"))
  for url in [first, first, second] { manager.open(url, host: remote, port: port, ws: ws) }
  #expect(manager.items.count == 1)
  for _ in 0..<250 {
    if manager.items.isEmpty || manager.items.first?.ready == true { break }
    try await Task.sleep(for: .milliseconds(20))
  }
  let item = try #require(manager.items.first, "Forward failed \(ws.notice)")
  try #require(
    item.ready && item.local > 0 && item.local != port, "Listener unavailable \(ws.notice)")
  #expect(item.task.arguments?.joined().contains("secret") == false)
  let local = "http://localhost:\(item.local)"
  #expect(visits.map(\.absoluteString) == [local + "/a%2Fb?q=secret#frag", local + "/docs"])
  #expect(ws.noticeLink == visits.last)
  manager.open(first, host: remote, port: port, ws: ws)
  #expect(manager.items.count == 1 && visits.count == 3 && visits.first == visits.last)
  #expect(ws.noticeLink == visits.first)
  ws.forwardPort([:], manager: manager)
  let palette = try #require(ws.palette)
  #expect(palette.choices.count == 1)
  palette.visibleChoices(second.absoluteString).last?.run()
  #expect(ws.noticeLink?.absoluteString == local + "/docs" && visits.count == 3)
  palette.choices.first?.run()
  #expect(visits.count == 4 && visits.first == visits.last)
  let closeKey = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 1,
      windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: 36))
  #expect(ws.handle(closeKey) && ws.paletteConfirm == 1)
  palette.optionReturn?(item.id.uuidString)
  #expect(manager.items.isEmpty && ws.noticeLink == nil)
  // Closing right after launch must cancel all pending browser actions.
  manager.open(first, host: remote, port: port, ws: ws)
  let other = Host("lab2", "Other", remote.address)
  other.sessions = remote.sessions
  other.connected = true
  manager.open(first, host: other, port: port, ws: ws)
  #expect(manager.items.count == 2)
  ws.closeForward(manager: manager)
  ws.palette?.choices.first { $0.id == "all" }?.run()
  #expect(manager.items.isEmpty)
  try await Task.sleep(for: .milliseconds(200))
  #expect(visits.count == 4)
}
