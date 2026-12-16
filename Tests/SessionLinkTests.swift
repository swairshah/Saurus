import AppKit
import Testing

@testable import Saurus

private let sid = "session:01a27f09-2bd9-75f7-a1e0-aae34bd18d8e"
private let first = "window:01a27f09-2c17-732b-9cad-aeb68fc985e6"
private let second = "window:01a27f09-c1c6-710a-93b6-f2a78c072b26"
private let left = "block:01a27f09-c1b6-78d9-8449-7f568bc1dd30"
private let right = "block:01a27f09-2bac-737c-b47d-fee7d3a95f27"
private let shell = "block:01a27f08-7249-70bc-964b-1c805b52cb1b"

private func linkedSession() -> Session {
  func tab(_ id: String, _ panes: [String]) -> Object {
    let blocks: [Object] = panes.map {
      ["session_id": sid, "window_id": id, "block_id": $0, "program": "zsh"]
    }
    return [
      "window_id": id, "focused_block_id": panes[0],
      "layers": [["layer_id": id, "blocks": blocks]],
    ]
  }
  return Session([
    "session_id": sid, "label": "Work", "active_window_id": second,
    "windows": [tab(first, [left, right]), tab(second, [shell])],
  ])
}

@Test @MainActor func sessionLinkClipboardAndValidation() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for scheme in [SessionLink.Scheme.saurus, .rex] {
    for (window, block, suffix): (String?, String?, String) in [
      (nil, nil, ""), (first, nil, "?window_id=" + first),
      (first, left, "?window_id=" + first + "&block_id=" + left),
    ] {
      let link = try #require(SessionLink(session: sid, window: window, block: block))
      let expected = scheme.rawValue + "://session/" + sid + suffix
      #expect(link.copy(scheme, to: board))
      #expect(board.string(forType: .URL) == expected)
      #expect(board.string(forType: .string) == expected)
      let encoded = try #require(
        URL(string: expected.replacingOccurrences(of: "session:", with: "session%3A")))
      #expect(SessionLink(encoded) == link)
    }
  }
  let valid = "saurus://session/" + sid
  for raw in [
    "https://session/" + sid, "saurus://session/Work", "rex://session/" + first,
    "saurus://session/" + sid.dropFirst(8), "saurus://user@session/" + sid,
    "saurus://session:8080/" + sid, valid + "/extra", valid + "#fragment",
    valid + "?address=ssh://other", valid + "?block_id=" + first,
    valid + "?command=hello", valid + "?window_id=" + first + "&window_id=" + second,
  ] {
    let url = try #require(URL(string: String(raw)))
    #expect(SessionLink(url) == nil)
  }
}

@Test @MainActor func sessionLinkInTerminalText() throws {
  // NSMenu dispatches actions through NSApp even with an explicit target.
  _ = NSApplication.shared
  let link = try #require(SessionLink(session: sid, window: first, block: left))
  let url = try #require(link.url())
  let rex = try #require(link.url(.rex))
  let printed = "🚀 ('" + url.absoluteString + "')"
  for text in ["🚀 (" + url.absoluteString + ").", "🚀 \"" + url.absoluteString + "\"",
               "🚀 '" + url.absoluteString + "'", printed] {
    let pointer = (text as NSString).range(of: left).location
    #expect(VisibleLinks.sessionURL(in: text, pointer: pointer, hovered: nil) == url)
    #expect(VisibleLinks.sessionURL(in: text, pointer: 0, hovered: nil) == nil)
    #expect(VisibleLinks.sessionURL(in: text, pointer: pointer, hovered: "https://example.org") == nil)
    #expect(VisibleLinks.sessionURL(in: text, pointer: pointer, hovered: rex.absoluteString) == rex)
  }
  #expect(VisibleLinks.sessionURL(in: "rex://session/work", pointer: 3, hovered: nil) == nil)
  #expect(TerminalLink.decision(url.absoluteString, policy: "never") == .ignore)
  #expect(TerminalLink.decision(rex.absoluteString, policy: "ask") == .confirm(rex))
  #expect(TerminalLink.decision(url.absoluteString, policy: "always") == .open(url))
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var opened = false
  let actions = LinkMenu(value: url.absoluteString, clipboard: board, open: { opened = true })
  defer { withExtendedLifetime(actions) {} }
  let menu = actions.build()
  #expect(menu.items.map(\.title) == ["Open Link", "Copy Link"])
  menu.performActionForItem(at: 1)
  #expect(!opened && board.string(forType: .string) == url.absoluteString)
  menu.performActionForItem(at: 0)
  #expect(opened)
}

@Test @MainActor func sessionLinkResolvesTheRightHostAndPane() throws {
  let ws = activityFixture()
  let other = Host("remote", "Studio", "unix:///tmp/unused")
  ws.hosts.append(other)
  other.sessions = [linkedSession()]
  ws.collapsed = [other.id, sid]
  ws.hostFilter = .only(["local"])
  let link = try #require(SessionLink(session: sid, window: first, block: right))
  #expect(try !link.open(in: [ws]))
  #expect(ws.host === ws.local && other.bridge == nil)
  other.connected = true
  ws.input("Rename") { _ in Issue.record("The link should not submit a dialog") }
  #expect(throws: AutomationError.self) { try link.open(in: [ws]) }
  #expect(ws.host === ws.local && ws.palette != nil)
  ws.dismiss()
  ws.perform("session.switch")
  #expect(try link.open(in: [ws]))
  #expect(ws.host === other && ws.palette == nil && ws.collapsed.isEmpty)
  #expect(ws.hostFilter.includes(other))
  #expect(ws.tab?.id == first && ws.block?.id == right)
  let plain = try #require(SessionLink(session: sid))
  #expect(try plain.open(in: [ws]))
  #expect(ws.block?.id == right)
  let stale = try #require(SessionLink(session: sid, window: "window:" + UUID().uuidString))
  #expect(try stale.open(in: [ws]))
  #expect(ws.block?.id == right)
  let mismatch = try #require(SessionLink(session: sid, window: second, block: left))
  #expect(try mismatch.open(in: [ws]))
  #expect(ws.block?.id == shell)
  other.closingBlocks = [shell]
  #expect(try plain.open(in: [ws]))
  #expect(ws.tab?.id == first)
  ws.local.sessions.append(linkedSession())
  #expect(throws: AutomationError.self) { try link.open(in: [ws]) }
  other.connected = false
  ws.local.sessions = [Session(["session_id": sid, "windows": []])]
  #expect(throws: AutomationError.self) { try link.open(in: [ws]) }
  #expect(ws.local.sessions.first?.tabs.isEmpty == true)
}

@Test @MainActor func sessionLinkPrefersAnExistingWindow() throws {
  let a = activityFixture()
  let b = activityFixture()
  for ws in [a, b] { ws.local.sessions.append(linkedSession()) }
  b.local.active = sid
  b.local.sessions[1].active = first
  let link = try #require(SessionLink(session: sid, window: first, block: right))
  #expect(try link.open(in: [a, b]))
  #expect(a.local.active == "work" && b.block?.id == right)
}
