import AppKit

struct AutomationError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

// Always use the window's existing control connections. Paths supplied by
// Finder are local, even if the selected terminal is on another machine.
@MainActor
struct MacAutomation {
  let ws: Workspace
  // Saved Shortcuts references must never fall back to a name match.
  struct ID { let value: String }

  static var current: MacAutomation? {
    AppPresence.shared.current.map(MacAutomation.init)
  }

  static func ready() async throws -> MacAutomation {
    let presence = AppPresence.shared
    if presence.current == nil { presence.reveal() }
    for _ in 0..<400 {
      if let ws = presence.current, ws.isRunning, ws.local.connected {
        return MacAutomation(ws: ws)
      }
      if presence.serverPaused { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw AutomationError("Open a Saurus window and connect to the local server.")
  }

  var sessions: [SaurusScriptSession] {
    ws.hosts.filter(\.connected).flatMap { host in
      ws.sidebarSessions(on: host).map { SaurusScriptSession($0, host, local: ws.local) }
    }
  }

  var currentSession: SaurusScriptSession? {
    guard ws.host.connected, let session = ws.host.session else { return nil }
    return SaurusScriptSession(session, ws.host, local: ws.local)
  }

  var actions: [SaurusScriptAction] {
    var result = [SaurusScriptAction]()
    var seen = Set<String>()
    func append(_ id: String, _ item: Object, _ source: SaurusScriptAction.Source) {
      let schema = item.object("args")
      guard !id.isEmpty, !item.text("title").isEmpty,
        (schema["required"] as? [String] ?? []).isEmpty,
        (schema["minProperties"] as? Int ?? 0) == 0, seen.insert(id).inserted
      else { return }
      result.append(SaurusScriptAction(id, item, source))
    }
    for row in Workspace.offeredActions {
      let id = row.text("name")
      guard id != "client.key.forward", ClientActions.accepts(id, [:]) else { continue }
      append(id, row, .client)
    }
    let lua = ws.local.config.object("actions")
    for key in lua.keys.sorted() { append(key, lua.object(key), .lua) }
    let block = ws.host.config.object("block_actions")
    if let creator = ws.block?.creator.nonempty {
      for key in block.keys.sorted() where key.hasPrefix(creator + ".") {
        append(key, block.object(key), .block)
      }
    }
    return result
  }

  func resolve<T: SaurusScriptObject>(_ value: Any, among items: [T], kind: String) throws -> T {
    let id = (value as? T)?.uniqueID ?? (value as? ID)?.value
    guard let key = id ?? value as? String, !key.isEmpty else {
      throw AutomationError("Expected a \(kind) name or identifier.")
    }
    var matches = items.filter { $0.uniqueID == key }
    if matches.isEmpty && id == nil {
      matches = items.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }
    }
    guard matches.count == 1, let result = matches.first else {
      if matches.isEmpty { throw AutomationError("No \(kind) matches “\(key)”.") }
      throw AutomationError("Several \(kind)s match “\(key)”. Use the identifier instead.")
    }
    return result
  }

  private func target(_ value: Any) throws -> (Host, Session) {
    let row = try resolve(value, among: sessions, kind: "session")
    guard let h = ws.hosts.first(where: { $0.id == row.hostID && $0.connected }),
      let session = h.sessions.first(where: { $0.id == row.uniqueID })
    else { throw AutomationError("That session is no longer available.") }
    return (h, session)
  }

  func show(_ value: Any) throws {
    let (host, session) = try target(value)
    guard let tab = session.tab else { throw AutomationError("That session has no tabs.") }
    reveal(host, session)
    ws.select(host, tab)
    if ws.window != nil { AppPresence.shared.reveal() }
  }

  private func reveal(_ h: Host, _ s: Session) {
    ws.revealHost(h)
    ws.collapsed.remove(h.id)
    ws.collapsed.remove(s.id)
  }

  func perform(_ value: Any) async throws {
    let action = try resolve(value, among: actions, kind: "action")
    let name = action.uniqueID
    switch action.source {
    case .client:
      if let setting = preferences.first(where: { $0.action == name }) {
        ws.change(setting, [:])
      } else {
        ws.perform(name, origin: "api", fromAPI: true)
      }
    case .lua, .block:
      var params: Object = ["action": name, "origin": "api", "args": Object()]
      let source: Host
      if action.source == .lua {
        source = ws.local
        ws.actionContext(&params, session: ws.host.session?.id, block: ws.block?.id)
      } else {
        source = ws.host
        params["session_id"] = ws.host.session?.id
        params["block_id"] = ws.block?.id
      }
      let reply = try await source.automationRequest("client.action", params)
      if action.source == .lua { ws.handleActionReply(reply, from: source) }
    }
  }

  static func directory(_ value: Any?, local: Bool) throws -> String? {
    guard let value else { return nil }
    let path: String
    if let url = value as? URL {
      guard local, url.isFileURL else { throw AutomationError("Use a full path on the remote host.") }
      path = url.path
    } else if let text = value as? String {
      path = local ? (text as NSString).expandingTildeInPath : text
    } else {
      throw AutomationError("Expected a folder or a full path.")
    }
    guard path.hasPrefix("/"), !path.contains("\0") else {
      throw AutomationError("Use a full path for the working directory.")
    }
    if local {
      var folder: ObjCBool = false
      guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), folder.boolValue else {
        throw AutomationError("The folder “\(path)” is unavailable.")
      }
    }
    return path
  }

  func newSession(name: String? = nil, host: Any? = nil, folder: Any? = nil, command: String? = nil)
    async throws -> SaurusScriptSession
  {
    var h = ws.local
    if let host {
      let row = try resolve(host, among: ws.hosts.map(SaurusScriptHost.init), kind: "host")
      guard let target = ws.hosts.first(where: { $0.id == row.uniqueID && $0.connected }) else {
        throw AutomationError("Connect to \(row.name) before creating a session.")
      }
      h = target
    }
    return try await open(h, nil, name: name, folder: folder, command: command)
  }

  func run(_ command: String, in session: Any?, at folder: Any?) async throws -> SaurusScriptSession {
    if let session {
      let (host, selected) = try target(session)
      return try await open(host, selected, folder: folder, command: command)
    }
    if let target = ws.host.session {
      return try await open(ws.host, target, folder: folder, command: command)
    }
    return try await newSession(folder: folder, command: command)
  }

  func openFolders(_ folders: [URL], newSessions: Bool) async throws {
    for folder in folders {
      _ = try await open(ws.local, newSessions ? nil : ws.local.session, folder: folder)
    }
  }

  private func open(
    _ h: Host, _ session: Session?, name: String? = nil, folder: Any? = nil, command: String? = nil
  ) async throws -> SaurusScriptSession {
    let local = h === ws.local
    let directory = try Self.directory(folder, local: local)
      ?? session?.tab?.focused?.cwd.nonempty
      ?? (session == nil ? ws.option("terminal.new_sessions.default_folder").nonempty : nil)
    var options: Object
    if let command {
      guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !command.contains("\0")
      else { throw AutomationError("Enter a command line.") }
      // Let the target host choose its shell. Keep both arguments separate
      // from the wrapper and stop if the server fell back to its home folder.
      // The default folder can be "~" or "~/…". Expand it on the
      // machine running the command, without evaluating its contents.
      let wrapper = #"""
        case "$1" in
          "") ;;
          "~") cd "$HOME" || exit 1 ;;
          "~/"*) cd "$HOME/${1#*/}" || exit 1 ;;
          /*) cd "$1" || exit 1 ;;
          *) echo "Expected a full path or home directory" >&2; exit 1 ;;
        esac
        exec "${SHELL:-/bin/sh}" -lc "$2"
        """#
      options = [
        "command": ["/bin/sh", "-c", wrapper, "saurus", directory ?? "", command],
        "shell": "none", "login": false, "exit": ["on_completion": false],
      ]
      if let directory { options["cwd"] = directory }
    } else {
      do {
        options = try TerminalLaunch.options(
          local: local, command: ws.option("terminal.shell.command"), directory: directory)
      } catch let issue as TerminalLaunch.Issue { throw AutomationError(issue.rawValue) }
    }
    let layout: Object = ["block": ["flavor": "com.superlogical.terminal.shell", "options": options]]
    let args: Object
    if let session {
      args = ["session_id": session.id, "focus": true, "layout": layout]
    } else {
      args = ["label": name ?? "", "initial_windows": [["layout": layout]]]
    }
    let generation = h.connectionGeneration
    let reply = try await h.automationRequest(session == nil ? "session.create" : "session.new_window", args)
    let sid = session?.id ?? reply.text("session_id")
    let wid = reply.text("window_id").nonempty ?? reply.rows("initial_windows").first?.text("window_id")
    // A response can precede the snapshot. The returned AppleScript
    // reference must already resolve in the very next statement.
    for _ in 0..<400 {
      guard h.connected, h.connectionGeneration == generation, ws.hosts.contains(where: { $0 === h })
      else { throw AutomationError("The host disconnected while opening the tab.") }
      if let s = h.sessions.first(where: { $0.id == sid }),
        let tab = s.tabs.first(where: { $0.id == wid })
      {
        reveal(h, s)
        ws.select(h, tab)
        return SaurusScriptSession(s, h, local: ws.local)
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw AutomationError("The server accepted the request but the new tab is not visible yet.")
  }
}

extension Host {
  fileprivate func automationRequest(_ method: String, _ args: Object) async throws -> Object {
    guard connected, let bridge else { throw AutomationError("\(label) is offline.") }
    let key = UUID().uuidString
    return try await withCheckedThrowingContinuation { reply in
      routes[key] = { msg in
        if let error = msg.object("error").text("message").nonempty {
          reply.resume(throwing: AutomationError(error))
        } else {
          reply.resume(returning: msg.object("payload"))
        }
      }
      bridge.send(method, args, id: key)
      DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
        self?.routes.removeValue(forKey: key)?(["error": ["message": "The server did not respond in time."]])
      }
    }
  }
}
