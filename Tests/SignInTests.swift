import AppKit
import Testing

@testable import Saurus

private func signInPage(_ callback: String, key: String = "redirect_uri") -> String {
  let escaped = callback.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
  return "https://login.example.invalid/authorize?\(key)=\(escaped)&state=private%2Btoken"
}

@Test func remoteSignInRedirects() throws {
  func parse(_ url: String, remote: Bool = true) -> OpenDestination? {
    OpenDestination.parse(url, remote: remote, policy: "never")
  }
  for (host, key) in [("localhost", "redirect_uri"), ("[::1]", "redirect_url"), ("127.0.0.1", "callback_url")] {
    let page = signInPage("http://\(host):52001/signin?nonce=a%20b", key: key)
    let url = try #require(URL(string: page))
    let callback = try #require(ForwardDestination("\(host):52001", local: 52001))
    #expect(parse(page) == .signIn(url, callback))
    #expect(parse(page, remote: false) == .web(url))
    #expect(parse(page + "&redirect_uri=https://example.invalid") == nil)
  }
  for callback in [
    "http://localhost:1", "http://localhost", "http://localhost:65536", "file://localhost:5555",
    "http://user@localhost:3456", "http://localhost:3456/callback#secret", "http://localhost:7777/\n",
  ] {
    #expect(parse(signInPage(callback)) == nil, "Accepted unsafe callback \(callback)")
  }
  for page in [
    signInPage("http://localhost.example.invalid:3456"),
    signInPage("http://127.0.0.1:3456", key: "description"),
    signInPage("http://192.0.2.1:5000"), signInPage("https://example.invalid/login"),
    signInPage("http%3A%2F%2Flocalhost%3A3456"),
  ] {
    #expect(parse(page) == .web(URL(string: page)!))
  }
  let insecure = signInPage("http://localhost:54321").replacingOccurrences(of: "https:", with: "http:")
  #expect(parse(insecure) == nil)
}

@Test @MainActor func signInApprovalAndLifecycle() async throws {
  _ = NSApplication.shared
  let fm = FileManager.default
  let helper = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try "#!/bin/sh\necho 'http://[::1]:52001'\nexec /bin/cat >/dev/null\n"
    .write(to: helper, atomically: true, encoding: .utf8)
  defer { try? fm.removeItem(at: helper) }
  try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
  let ws = Workspace(helperURL: helper)
  let peer = Host("lab", "Studio", "unix:///tmp/example.invalid")
  peer.workspace = ws
  peer.sessions = [Session(["session_id": "session:fixture"])]
  peer.connected = true
  ws.host = peer
  let page = signInPage("http://[::1]:52001/callback")
  var launches = 0
  var approve = false
  var browser = false
  var replies = [Bool]()
  ws.openForwards = PortForwards {
    #expect($0.absoluteString == page)
    launches += 1
    return browser
  }
  defer { ws.openForwards.stopAll() }
  ws.confirmOpen = { alert in
    #expect(alert.informativeText.contains("login.example.invalid"))
    #expect(alert.informativeText.contains("[::1]:52001"))
    #expect(!alert.informativeText.contains("private"))
    return approve
  }
  func request() {
    ws.receiveOpen(page, from: peer, fromNetwork: true) { replies.append($0) }
  }
  request()
  #expect(replies == [false] && launches == 0 && ws.openForwards.items.isEmpty)
  approve = true
  request()
  ws.openForwards.stopAll()
  #expect(replies == [false, false] && launches == 0)
  // A stale listener cannot launch the old URL on a new connection.
  request()
  peer.connectionGeneration &+= 1
  for _ in 0..<150 where replies.count < 3 { try await Task.sleep(for: .milliseconds(20)) }
  #expect(replies == [false, false, false] && launches == 0 && ws.openForwards.items.isEmpty)
  request()
  for _ in 0..<150 where replies.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
  #expect(replies == [false, false, false, false] && launches == 1 && ws.openForwards.items.isEmpty)
  browser = true
  request()
  for _ in 0..<150 where replies.count < 5 { try await Task.sleep(for: .milliseconds(20)) }
  #expect(replies.last == true && launches == 2)
  request()
  #expect(replies.last == false && replies.count == 6 && launches == 2)
  #expect(ws.openForwards.items.count == 1)
  peer.detach("Disconnected")
  #expect(ws.openForwards.items.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_SIGNIN_LAB"] != nil))
@MainActor func desktopSignIn() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  let remote = Host("lab", "Studio", try #require(env["SAURUS_SIGNIN_LAB"]))
  let port = try #require(env["SAURUS_SIGNIN_PORT"].flatMap(Int.init))
  let ready = try #require(env["SAURUS_SIGNIN_READY"])
  let page = signInPage("http://localhost:\(port)/callback")
  ws.hosts = [remote]
  ws.host = remote
  ws.prefs = ["general.client.remote_control": "true"]
  var visits = [URL]()
  var approvals = 0
  ws.openForwards = PortForwards { url in
    visits.append(url)
    return true
  }
  ws.confirmOpen = { alert in
    approvals += 1
    #expect(!alert.informativeText.contains("private"))
    return true
  }
  ws.connect(remote)
  defer { ws.stop(); ws.openForwards.stopAll() }
  func waitFor(_ step: String, _ ready: () -> Bool) async throws {
    for _ in 0..<800 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "\(step) \(remote.status) \(ws.notice)", code: 1)
  }
  try await waitFor("session") { remote.connected && remote.session != nil }
  try page.write(toFile: ready, atomically: true, encoding: .utf8)
  try await waitFor("browser") { !visits.isEmpty }
  let entry = try #require(ws.openForwards.items.first)
  #expect(approvals == 2 && visits.map(\.absoluteString) == [page])
  #expect(entry.ready && entry.signIn && entry.local == port && entry.remote == port)
  #expect(entry.link == nil && entry.waiting.isEmpty && ws.noticeLink == nil)
  #expect(!entry.serves(entry.target, on: remote))
  #expect(!entry.task.arguments!.joined().contains("private") && !ws.notice.contains("private"))
  #expect(ws.notice.contains("sign-in"))
  try await waitFor("cleanup") { ws.openForwards.items.isEmpty }
  #expect(visits.count == 1 && !entry.task.isRunning)
}
