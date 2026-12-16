import AppKit
import SwiftUI

// Links address objects already known to this Mac. They never contain a
// server address, a command, credentials or the human-readable session name.
struct SessionLink: Equatable {
  let session: String
  let window: String?
  let block: String?

  enum Scheme: String { case saurus, rex }

  private static func valid(_ value: String, _ type: String) -> Bool {
    let prefix = type + ":"
    return value.hasPrefix(prefix) && value.utf8.count == prefix.utf8.count + 36
      && UUID(uuidString: String(value.dropFirst(prefix.count))) != nil
  }

  init?(session: String, window: String? = nil, block: String? = nil) {
    guard Self.valid(session, "session"),
      window.map({ Self.valid($0, "window") }) ?? true,
      block.map({ Self.valid($0, "block") }) ?? true
    else { return nil }
    self.session = session
    self.window = window
    self.block = block
  }

  init?(_ url: URL) {
    guard url.absoluteString.utf8.count <= 1024,
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      Scheme(rawValue: parts.scheme?.lowercased() ?? "") != nil,
      parts.host?.lowercased() == "session", parts.user == nil, parts.password == nil,
      parts.port == nil, parts.fragment == nil, parts.path.hasPrefix("/")
    else { return nil }
    var ids = [String: String]()
    for item in parts.queryItems ?? [] {
      guard ["window_id", "block_id"].contains(item.name), ids[item.name] == nil,
        let value = item.value
      else { return nil }
      ids[item.name] = value
    }
    self.init(
      session: String(parts.path.dropFirst()), window: ids["window_id"], block: ids["block_id"])
  }

  func url(_ scheme: Scheme = .saurus) -> URL? {
    var parts = URLComponents()
    parts.scheme = scheme.rawValue
    parts.host = "session"
    parts.path = "/" + session
    var items = [URLQueryItem]()
    if let window { items.append(URLQueryItem(name: "window_id", value: window)) }
    if let block { items.append(URLQueryItem(name: "block_id", value: block)) }
    if !items.isEmpty { parts.queryItems = items }
    return parts.url
  }

  @MainActor func copy(_ scheme: Scheme, to board: NSPasteboard) -> Bool {
    guard let url = url(scheme) else { return false }
    let item = NSPasteboardItem()
    item.setString(url.absoluteString, forType: .string)
    item.setString(url.absoluteString, forType: .URL)
    board.clearContents()
    return board.writeObjects([item])
  }

  // A stale window ID falls back to the session's selected tab. A block
  // must still belong to that session, even if it was moved elsewhere.
  @MainActor func open(in windows: [Workspace]) throws -> Bool {
    var matches = [PaneDestination]()
    var hosts = Set<String>()
    for ws in windows {
      for h in ws.hosts where h.connected {
        guard let group = h.sessions.first(where: { $0.id == session }) else { continue }
        if !ws.isQuick { hosts.insert(h.id) }
        func live(_ pane: Block) -> Bool { !h.closingBlocks.contains(pane.id) }
        let tabs = group.tabs.filter { $0.blocks.contains(where: live) }
        let requested = tabs.first(where: { $0.id == window })
        let containing = block.flatMap { id in
          tabs.first { $0.blocks.contains { $0.id == id && live($0) } }
        }
        guard
          let tab = requested ?? containing ?? tabs.first(where: { $0.id == group.active })
            ?? tabs.first
        else { continue }
        let panes = tab.blocks.filter(live)
        guard
          let pane = panes.first(where: { $0.id == block })
            ?? panes.first(where: { $0.id == tab.focus }) ?? panes.first
        else { continue }
        let match = PaneDestination(ws: ws, host: h, tab: tab, block: pane.id)
        if !ws.isQuick || match.showing {
          hosts.insert(h.id)
          matches.append(match)
        }
      }
    }
    guard !hosts.isEmpty else { return false }
    guard hosts.count == 1 else {
      throw AutomationError("This session exists on more than one host.")
    }
    guard let target = PaneDestination.preferred(matches) else {
      throw AutomationError("This session has no open tabs.")
    }
    let ws = target.ws
    guard ws.pendingClose == nil, ws.window?.attachedSheet == nil,
      ws.palette == nil || ws.palette?.passesOutsideClicks == true
    else { throw AutomationError("Finish the open dialog before switching sessions.") }
    if ws.palette != nil { ws.dismiss() }
    if ws.activityPopup != nil { ws.dismissActivityPopup() }
    if ws.filtering { ws.endTabFilter() }
    ws.revealHost(target.host)
    ws.collapsed.remove(target.host.id)
    ws.collapsed.remove(session)
    target.open()
    return true
  }
}

struct CopySessionLink: View {
  let ws: Workspace
  let link: SessionLink?
  var body: some View {
    if let link {
      let kind = link.block != nil ? "Pane" : link.window != nil ? "Tab" : "Session"
      Button("Copy \(kind) Link") { copy(link, .saurus) }
        .modifierKeyAlternate(.option) {
          Button("Copy Rex \(kind) Link") { copy(link, .rex) }
        }
    }
  }

  private func copy(_ link: SessionLink, _ scheme: SessionLink.Scheme) {
    ws.show(link.copy(scheme, to: .general) ? "Link copied" : "Couldn’t copy link")
  }
}
