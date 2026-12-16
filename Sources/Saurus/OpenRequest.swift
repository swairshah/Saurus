import AppKit

enum OpenDestination: Equatable {
  case web(URL)
  case file(URL)
  case forward(URL, Int)
  case signIn(URL, ForwardDestination)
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
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        return .forward(url, port)
      }
      return remote ? remoteWeb(url) : .web(url)
    }
  }

  // Examine only a top-level redirect, decoded once. The original provider URL
  // must survive intact, including the exact encoding of state and signatures.
  private static func remoteWeb(_ page: URL) -> Self? {
    let names = ["redirect_uri", "redirect_url", "redirecturi", "redirecturl", "callback_url", "callbackurl"]
    let redirects = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?
      .filter { names.contains($0.name.lowercased()) } ?? []
    for item in redirects {
      guard let raw = item.value, let parts = URLComponents(string: raw),
        let host = parts.host?.lowercased(),
        ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
      else { continue }
      guard redirects.count == 1, page.scheme?.lowercased() == "https",
        raw.rangeOfCharacter(from: .controlCharacters) == nil,
        parts.scheme?.lowercased() == "http", parts.user == nil, parts.password == nil,
        parts.fragment == nil, let port = parts.port, (1024...65535).contains(port),
        let target = ForwardDestination("\(host == "::1" ? "[::1]" : host):\(port)", local: port),
        raw.dropFirst("http://".count).prefix(while: { !"/?#".contains($0) }).lowercased()
          == target.address
      else { return nil }
      return .signIn(page, target)
    }
    return .web(page)
  }
}

extension Workspace {
  func receiveOpen(
    _ raw: String, from source: Host, fromNetwork: Bool, completion: @escaping (Bool) -> Void = { _ in }
  ) {
    let remote = source !== local
    let generation = source.connectionGeneration
    guard
      let destination = OpenDestination.parse(
        raw, remote: remote, policy: option("terminal.links.custom_schemes"))
    else { return completion(false) }
    if case .web(let url) = destination, !remote, !fromNetwork {
      return completion(NSWorkspace.shared.open(url))
    }
    let alert = NSAlert()
    var accept = "Open"
    switch destination {
    case .file(let url):
      // A network client must not be able to resolve its paths against this Mac.
      if fromNetwork && !remote { return completion(false) }
      alert.messageText =
        remote ? "Download a file from \(source.label)?" : "Open this file on your Mac?"
      alert.informativeText = url.path
      if remote { accept = "Download and Preview" }
    case .forward(_, let port):
      alert.messageText = "Open port \(port) on \(source.label) through a local forward?"
      alert.informativeText =
        raw + "\n\nClose the forward in Settings → Server when you’re finished."
      accept = "Forward and Open"
    case .signIn(let page, let target):
      alert.messageText = "Sign in on \(source.label)?"
      let site = (page.host ?? "") + (page.port.map { ":\($0)" } ?? "")
      alert.informativeText =
        "Open https://\(site) and temporarily forward \(target.address) from this Mac to \(source.label). The forward closes after the reply or after 10 minutes."
      accept = "Forward and Open"
    case .web, .other:
      alert.messageText = "Open a link requested by \(source.label)?"
      alert.informativeText = raw
    }
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: accept)
    guard confirmOpen(alert), generation == source.connectionGeneration else { return completion(false) }
    switch destination {
    case .web(let url), .other(let url): completion(NSWorkspace.shared.open(url))
    case .signIn(let page, let target):
      openForwards.signIn(page, target: target, host: source, ws: self, completion: completion)
    case .forward(let url, let port):
      openForwards.open(url, host: source, port: port, ws: self)
      completion(true)
    case .file(let url):
      if remote {
        previewRemote(url, host: source)
        return completion(true)
      }
      guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
        values.isRegularFile == true, values.isSymbolicLink != true
      else { return completion(false) }
      completion(NSWorkspace.shared.open(url))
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
