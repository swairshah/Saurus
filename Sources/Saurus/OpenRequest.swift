import AppKit

enum OpenDestination: Equatable {
  case web(URL)
  case file(URL)
  case forward(URL, Int)
  case other(URL)

  static func parse(_ raw: String, remote: Bool, policy: String) -> Self? {
    guard raw.utf8.count <= 8192, raw.rangeOfCharacter(from: .controlCharacters) == nil,
      let u = URL(string: raw), u.user == nil, u.password == nil
    else { return nil }
    if u.isFileURL {
      guard let decoded = raw.removingPercentEncoding,
        decoded.rangeOfCharacter(from: .controlCharacters) == nil,
        (u.host ?? "").isEmpty, u.path.hasPrefix("/"), !u.path.hasPrefix("//"),
        !u.lastPathComponent.isEmpty, u.query == nil, u.fragment == nil,
        u.path.rangeOfCharacter(from: .controlCharacters) == nil,
        ![".", ".."].contains(u.lastPathComponent)
      else { return nil }
      return .file(u.standardizedFileURL)
    }
    switch TerminalLink.decision(raw, policy: policy) {
    case .ignore: return nil
    case .confirm(let url): return .other(url)
    case .open(let url):
      guard ["http", "https"].contains(url.scheme?.lowercased()) else { return .other(url) }
      let host = (url.host ?? "").lowercased()
      if remote && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) {
        guard let port = url.port, (1...65535).contains(port) else { return nil }
        return .forward(url, port)
      }
      return .web(url)
    }
  }
}

extension Workspace {
  func receiveOpen(_ raw: String, from source: Host, fromNetwork: Bool) -> Bool {
    let remote = source !== local
    guard
      let destination = OpenDestination.parse(
        raw, remote: remote, policy: option("terminal.links.custom_schemes"))
    else { return false }
    if case .web(let url) = destination, !remote, !fromNetwork {
      return NSWorkspace.shared.open(url)
    }
    let alert = NSAlert()
    var accept = "Open"
    switch destination {
    case .file(let url):
      // A network client must not be able to resolve its paths against this Mac.
      if fromNetwork && !remote { return false }
      alert.messageText =
        remote ? "Download a file from \(source.label)?" : "Open this file on your Mac?"
      alert.informativeText = url.path
      if remote { accept = "Download and Preview" }
    case .forward(_, let port):
      alert.messageText = "Forward localhost port \(port) to \(source.label) and open this link?"
      alert.informativeText =
        raw + "\n\nClose the forward in Settings → Server when you’re finished."
      accept = "Forward and Open"
    case .web, .other:
      alert.messageText = "Open a link requested by \(source.label)?"
      alert.informativeText = raw
    }
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: accept)
    guard alert.runModal() == .alertSecondButtonReturn else { return false }
    switch destination {
    case .web(let url), .other(let url): return NSWorkspace.shared.open(url)
    case .forward(let url, let port):
      PortForwards.shared.open(url, host: source, port: port, ws: self)
      return true
    case .file(let url):
      if remote {
        previewRemote(url, host: source)
        return true
      }
      guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
        values.isRegularFile == true, values.isSymbolicLink != true
      else { return false }
      return NSWorkspace.shared.open(url)
    }
  }

  func previewRemote(_ url: URL, host: Host) {
    guard let pane = host.block, host.connected, !host.address.isEmpty,
      VisibleLinks.safeFile(url.path)
    else {
      show("Select a connected terminal with a valid file path.")
      return
    }
    preview.show(
      LinkSelection(links: [.file(url.path)]), source: PreviewSource(self, host, pane),
      parent: window)
  }
}

extension PortForwards {
  func open(_ url: URL, host: Host, port: Int, ws: Workspace) {
    let existing = items.first(where: {
      $0.hostID == host.id && $0.local == port && $0.remote == port
    })
    if existing == nil { start(host, local: port, remote: port, ws: ws) }
    guard
      let entry = items.first(where: {
        $0.hostID == host.id && $0.local == port && $0.remote == port
      })
    else { return }
    let pid = entry.task.processIdentifier
    Task { [weak ws] in
      // Only open the browser once our specific helper owns the listener.
      // A probe connection would send an empty request to the remote service.
      for _ in 0..<24 {
        guard entry.task.isRunning, items.contains(where: { $0.id == entry.id }) else { return }
        let ready = await Task.detached {
          let check = Process()
          check.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
          check.arguments = [
            "-nP", "-a", "-p", String(pid), "-iTCP:\(port)", "-sTCP:LISTEN", "-Fp",
          ]
          check.standardOutput = FileHandle.nullDevice
          check.standardError = FileHandle.nullDevice
          do {
            try check.run()
            check.waitUntilExit()
            return check.terminationStatus == 0
          } catch { return false }
        }.value
        if ready && entry.task.isRunning {
          if var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            if parts.host == "::1" || parts.host == "[::1]" { parts.host = "127.0.0.1" }
            if let local = parts.url { NSWorkspace.shared.open(local) }
          }
          return
        }
        try? await Task.sleep(for: .milliseconds(180))
      }
      if existing == nil { stop(entry) }
      ws?.show("The local forward did not become ready.")
    }
  }
}
