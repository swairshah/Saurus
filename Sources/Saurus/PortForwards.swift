import AppKit
import Combine

struct ForwardDestination: Equatable {
  let url: URL
  let host: String
  let port: Int
  let local: Int

  init?(_ value: String, local: Int = 0) {
    let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty, (0...65535).contains(local),
      raw.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    var requested = local
    let source: String
    if raw.contains("://") {
      source = raw
    } else if Int(raw) != nil {
      source = "http://localhost:" + raw
    } else {
      let pair = raw.split(separator: ":", omittingEmptySubsequences: false)
      if pair.count == 2, let fixed = Int(pair[0]), Int(pair[1]) != nil {
        guard (1...65535).contains(fixed), local == 0 else { return nil }
        requested = fixed
        source = "http://localhost:" + pair[1]
      } else {
        source = "http://" + raw
      }
    }
    guard let parts = URLComponents(string: source),
      let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let name = parts.host?.lowercased(), !name.isEmpty, !name.hasPrefix("-"),
      !name.contains(".."),
      name.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
      parts.user == nil, parts.password == nil, let url = parts.url,
      let authority = source.components(separatedBy: "://").dropFirst().first?
        .prefix(while: { !"/?#".contains($0) }), !authority.hasSuffix(":"),
      parts.port != nil || raw.contains("://")
    else { return nil }
    let port = parts.port ?? (scheme == "https" ? 443 : 80)
    guard (1...65535).contains(port) else { return nil }
    self.url = url
    self.host = name.contains(":") && !name.hasPrefix("[") ? "[\(name)]" : name
    self.port = port
    self.local = requested
  }

  var address: String { "\(host):\(port)" }
  var loopback: Bool { ["localhost", "127.0.0.1", "[::1]"].contains(host) }

  static func localURL(_ url: URL, port: Int) -> URL? {
    guard (1...65535).contains(port),
      var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    parts.host = "localhost"
    parts.port = port
    return parts.url
  }
}

@MainActor final class PortForwards: ObservableObject {
  static let shared = PortForwards()
  struct Entry: Identifiable {
    let id = UUID()
    let host, hostID: String
    let target: ForwardDestination
    let task: Process
    weak var owner: Workspace?
    var local: Int
    var ready = false
    var waiting = [URL]()
    var remote: Int { target.port }
    var link: URL? { ready ? ForwardDestination.localURL(target.url, port: local) : nil }
    var mapping: String {
      let source = local == 0 ? "localhost" : "localhost:\(local)"
      let destination = target.loopback ? "\(host):\(remote)" : "\(target.address) via \(host)"
      return "\(source) → \(destination)"
    }
    func serves(_ destination: ForwardDestination, on peer: Host) -> Bool {
      guard hostID == peer.id, remote == destination.port, task.isRunning else { return false }
      if destination.local != 0 && destination.local != local { return false }
      if target.host == destination.host { return true }
      return target.loopback && destination.loopback
        && target.host != "[::1]" && destination.host != "[::1]"
    }
  }

  @Published private(set) var items = [Entry]()
  private let visit: (URL) -> Bool
  init(visit: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
    self.visit = visit
  }

  func restore(_ host: Host, ws: Workspace) {
    guard host.connected, host.session != nil else { return }
    for port in ws.hostPreferences.ports(host.record) {
      if !items.contains(where: {
        $0.hostID == host.id && $0.target.loopback && $0.local == port && $0.remote == port
      }) {
        start(host, local: port, remote: port, ws: ws)
      }
    }
  }

  func start(_ host: Host, local: Int, remote: Int, ws: Workspace) {
    guard (1...65535).contains(local),
      let destination = ForwardDestination(String(remote), local: local)
    else {
      ws.show("Use port numbers from 1 through 65535.")
      return
    }
    start(host, target: destination, ws: ws)
  }

  func open(_ url: URL, host: Host, port: Int, ws: Workspace) {
    guard let target = ForwardDestination(url.absoluteString), target.loopback, target.port == port
    else {
      ws.show("Invalid localhost link.")
      return
    }
    start(host, target: target, ws: ws, open: true)
  }

  func start(_ host: Host, target: ForwardDestination, ws: Workspace, open: Bool = false) {
    guard let sid = host.session?.id, host.connected else {
      ws.show("Select a connected session first.")
      return
    }
    if let i = items.firstIndex(where: { $0.serves(target, on: host) }) {
      if items[i].ready {
        if open {
          openURL(items[i], original: target.url, ws: ws)
        } else {
          let item = items[i]
          ws.show(item.mapping, copyLink: ForwardDestination.localURL(target.url, port: item.local))
        }
      } else if open && !items[i].waiting.contains(target.url) {
        items[i].waiting.append(target.url)
      }
      return
    }
    guard target.local == 0 || !items.contains(where: { $0.local == target.local }) else {
      ws.show("Port \(target.local) is already forwarded.")
      return
    }
    let task = Process()
    let entry = Entry(
      host: host.label, hostID: host.id, target: target, task: task, owner: ws, local: target.local,
      waiting: open ? [target.url] : [])
    task.executableURL =
      ws.helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    var args = [String]()
    if !host.address.isEmpty {
      args = ["-S", host.address.contains("://") ? host.address : "ssh://" + host.address]
    }
    // Keep paths and queries inside the app. The helper only needs the
    // destination socket, and reports readiness without a probe request.
    task.arguments =
      args + [
        "forward", "open", "--url-only", "-s", sid, "--port", String(target.local), target.address,
      ]
    task.standardInput = FileHandle.nullDevice
    let output = Pipe()
    task.standardOutput = output
    let errors = Pipe()
    task.standardError = errors
    let diagnostics = HelperDiagnostics(errors, limit: 512)
    let entryID = entry.id
    task.terminationHandler = { [weak self, weak ws] _ in
      diagnostics.onFinish { [weak self, weak ws] error in
        guard let self, let i = self.items.firstIndex(where: { $0.id == entryID }) else { return }
        let entry = self.items.remove(at: i)
        ws?.show(
          error.trimmingCharacters(in: .whitespacesAndNewlines).nonempty
            ?? "Closed \(entry.mapping)")
      }
    }
    do {
      if !host.address.isEmpty
        && (host.address.hasPrefix("ssh://") || !host.address.contains("://"))
      {
        task.environment = try SSHAgent(ws.prefs).environment(
          for: host.address, base: ProcessInfo.processInfo.environment)
      }
      try task.run()
      items.append(entry)
    } catch {
      ws.show(error.localizedDescription)
      return
    }
    let handle = output.fileHandleForReading
    Task { [weak self, weak ws] in
      let port = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(returning: Self.readPort(handle))
        }
      }
      guard let self, let i = items.firstIndex(where: { $0.id == entryID }),
        items[i].task.isRunning, let port
      else { return }
      guard target.local == 0 || port == target.local else {
        stop(items[i])
        ws?.show("The forward opened on an unexpected port.")
        return
      }
      let pending = items[i].waiting
      items[i].local = port
      items[i].waiting.removeAll()
      items[i].ready = true
      guard let ws else { return }
      let current = items[i]
      if pending.isEmpty { ws.show(current.mapping, copyLink: current.link) }
      for url in pending { openURL(current, original: url, ws: ws) }
    }
  }

  private nonisolated static func readPort(_ handle: FileHandle) -> Int? {
    defer { try? handle.close() }
    var data = Data()
    // The long-lived helper leaves stdout open after its one-line response.
    // A fixed-size FileHandle read can wait for the entire buffer on macOS.
    while data.count < 512 {
      let bytes = handle.availableData
      guard !bytes.isEmpty else { return nil }
      data.append(bytes)
      if let end = data.firstIndex(of: 10) {
        let line = String(decoding: data.prefix(upTo: end), as: UTF8.self)
        guard let raw = line.split(separator: ":").last, let port = Int(raw),
          line == "http://localhost:\(port)", (1...65535).contains(port)
        else { return nil }
        return port
      }
    }
    return nil
  }

  func openURL(_ entry: Entry, original: URL? = nil, ws: Workspace) {
    guard let current = items.first(where: { $0.id == entry.id }),
      current.ready, current.task.isRunning,
      let link = ForwardDestination.localURL(original ?? current.target.url, port: current.local)
    else {
      ws.show("This forward isn’t ready.")
      return
    }
    ws.show(current.mapping, copyLink: link)
    if !visit(link) { ws.show("Couldn’t open \(link.absoluteString).", copyLink: link) }
  }

  func stop(_ entry: Entry) {
    guard let index = items.firstIndex(where: { $0.id == entry.id }) else { return }
    let current = items.remove(at: index)
    if let ws = current.owner, ws.noticeLink?.port == current.local { ws.notice = "" }
    if current.task.isRunning { current.task.terminate() }
  }
  func stop(hostID: String) {
    for item in items where item.hostID == hostID { stop(item) }
  }
  func stopAll() { for entry in items { stop(entry) } }
}
