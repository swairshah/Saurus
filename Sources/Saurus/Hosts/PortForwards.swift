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
    weak var peer: Host?
    let signIn: Bool
    var ready = false
    var waiting = [URL]()
    var remote: Int { target.port }
    var link: URL? { ready && !signIn ? ForwardDestination.localURL(target.url, port: local) : nil }
    var mapping: String {
      if signIn { return "Sign-in · \(target.address) → \(host):\(remote)" }
      let source = local == 0 ? "localhost" : "localhost:\(local)"
      let destination = target.loopback ? "\(host):\(remote)" : "\(target.address) via \(host)"
      return "\(source) → \(destination)"
    }
    func serves(_ destination: ForwardDestination, on peer: Host) -> Bool {
      guard !signIn, hostID == peer.id, remote == destination.port, task.isRunning else { return false }
      if destination.local != 0 && destination.local != local { return false }
      if target.host == destination.host { return true }
      return target.loopback && destination.loopback
        && target.host != "[::1]" && destination.host != "[::1]"
    }
  }

  @Published private(set) var items = [Entry]()
  // Keep authorization URLs out of the published entries, helper arguments,
  // diagnostics and links. Drop them as soon as the listener is ready.
  private struct SignIn {
    let page: URL
    let generation: UInt64
    let endpoint: String
    let completion: (Bool) -> Void
  }
  private var pendingSignIns = [UUID: SignIn]()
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
    start(host, target: target, ws: ws, open: open, signIn: nil)
  }

  func signIn(
    _ page: URL, target: ForwardDestination, host: Host, ws: Workspace,
    completion: @escaping (Bool) -> Void
  ) {
    guard host !== ws.local, !host.activeAddress.isEmpty, target.loopback,
      target.port >= 1024, target.local == target.port
    else { return completion(false) }
    let request = SignIn(
      page: page, generation: host.connectionGeneration, endpoint: host.activeAddress,
      completion: completion)
    start(host, target: target, ws: ws, open: false, signIn: request)
  }

  private func start(
    _ host: Host, target: ForwardDestination, ws: Workspace, open: Bool, signIn: SignIn?
  ) {
    guard let sid = host.session?.id, host.connected else {
      ws.show("Select a connected session first.")
      signIn?.completion(false)
      return
    }
    if signIn == nil, let i = items.firstIndex(where: { $0.serves(target, on: host) }) {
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
      signIn?.completion(false)
      return
    }
    let task = Process()
    let entry = Entry(
      host: host.label, hostID: host.id, target: target, task: task, owner: ws, local: target.local,
      peer: host, signIn: signIn != nil, waiting: open ? [target.url] : [])
    task.executableURL =
      ws.helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    var args = [String]()
    if !host.address.isEmpty {
      args = ["-S", HostEndpoint.target(host.activeAddress)]
    }
    // Keep paths and queries inside the app. The helper only needs the
    // destination socket, and reports readiness without a probe request.
    args += ["forward", "open", "--url-only"]
    if signIn != nil {
      args.append("--sign-in")
      task.standardInput = Pipe()
    } else {
      task.standardInput = FileHandle.nullDevice
    }
    task.arguments = args + ["-s", sid, "--port", String(target.local), target.address]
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
        if entry.signIn {
          if let request = self.pendingSignIns.removeValue(forKey: entryID) {
            ws?.show("Couldn’t forward \(entry.target.address) for sign-in.")
            request.completion(false)
          } else {
            ws?.show("Closed the sign-in forward on port \(entry.local).")
          }
          return
        }
        ws?.show(
          error.trimmingCharacters(in: .whitespacesAndNewlines).nonempty
            ?? "Closed \(entry.mapping)")
      }
    }
    do {
      task.environment = try SSHAgent(ws.prefs).environment(
        for: host.address, base: ProcessInfo.processInfo.environment)
      try task.run()
      if let signIn {
        pendingSignIns[entryID] = signIn
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak ws] in
          guard let self, self.pendingSignIns[entryID] != nil,
            let current = self.items.first(where: { $0.id == entryID })
          else { return }
          self.stop(current)
          ws?.show("Timed out forwarding \(target.address) for sign-in.")
        }
      }
      items.append(entry)
    } catch {
      ws.show(error.localizedDescription)
      signIn?.completion(false)
      return
    }
    let handle = output.fileHandleForReading
    Task { [weak self, weak ws] in
      let port = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(returning: Self.readPort(handle))
        }
      }
      guard let self, let i = items.firstIndex(where: { $0.id == entryID }) else { return }
      guard items[i].task.isRunning, let port else {
        if items[i].signIn {
          stop(items[i])
          ws?.show("Couldn’t forward \(target.address) for sign-in.")
        }
        return
      }
      guard target.local == 0 || port == target.local else {
        stop(items[i])
        ws?.show("The forward opened on an unexpected port.")
        return
      }
      let pending = items[i].waiting
      items[i].local = port
      items[i].waiting.removeAll()
      items[i].ready = true
      let current = items[i]
      if let request = pendingSignIns.removeValue(forKey: entryID) {
        guard let ws, let peer = current.peer, peer.connected,
          peer.connectionGeneration == request.generation, peer.activeAddress == request.endpoint,
          visit(request.page)
        else {
          stop(current)
          ws?.show("Couldn’t open the sign-in page.")
          return request.completion(false)
        }
        ws.show("Forwarding \(target.address) to \(current.host) for sign-in.")
        return request.completion(true)
      }
      guard let ws else { return }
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
          line == "http://localhost:\(port)" || line == "http://[::1]:\(port)",
          (1...65535).contains(port)
        else { return nil }
        return port
      }
    }
    return nil
  }

  func openURL(_ entry: Entry, original: URL? = nil, ws: Workspace) {
    guard let current = items.first(where: { $0.id == entry.id }),
      !current.signIn, current.ready, current.task.isRunning,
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
    pendingSignIns.removeValue(forKey: current.id)?.completion(false)
  }
  func stopSignIns(for peer: Host) {
    for item in items where item.signIn && item.peer === peer { stop(item) }
  }
  func stop(hostID: String) {
    for item in items where item.hostID == hostID { stop(item) }
  }
  func stopAll() { for entry in items { stop(entry) } }
}
