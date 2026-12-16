import Foundation

enum HostEndpoint {
  static let localRexPath = NSHomeDirectory() + "/Library/Application Support/rex/server.sock"
  static let localRex = "unix://" + localRexPath

  static func normalized(_ raw: String) -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.hasPrefix("/"), !value.contains("://"), !value.contains("@"),
      let url = URLComponents(string: "https://" + value),
      url.host?.lowercased().hasSuffix(".ts.net") == true
    else { return value }
    return "https://" + (value.hasSuffix("/") ? String(value.dropLast()) : value)
  }

  // Only a bare SSH alias needs a scheme. A literal socket path may contain
  // spaces or percent signs and must reach the helper unchanged.
  static func target(_ value: String) -> String {
    if value.isEmpty || value.hasPrefix("/") || value.contains("://") { return value }
    let endpoint = normalized(value)
    return endpoint.hasPrefix("https://") ? endpoint : "ssh://" + value
  }

  // The bridge reports a port, never an alternate destination. Preserve
  // the user's scheme, hostname and any explicit port.
  static func resolved(_ value: String, port: String) -> String {
    guard port == "443" || port == "7297",
      var parts = URLComponents(string: normalized(value)), parts.scheme == "https",
      parts.host?.isEmpty == false, parts.port == nil
    else { return value }
    parts.port = Int(port)
    return parts.string ?? value
  }

  private static func socketPath(_ value: String) -> String? {
    if value.hasPrefix("/") { return value }
    guard value.hasPrefix("unix:///") else { return nil }
    return String(value.dropFirst("unix://".count))
  }

  static func isLocalRex(_ value: String) -> Bool {
    value == localRexPath || value == localRex || value.removingPercentEncoding == localRex
  }

  static func name(_ value: String) -> String {
    if isLocalRex(value) { return "Rex on This Mac" }
    if let socket = socketPath(value) {
      let path = socket as NSString
      let parent = (path.deletingLastPathComponent as NSString).lastPathComponent
      return parent.isEmpty || parent == "/" ? path.lastPathComponent : parent
    }
    let address = target(value)
    guard let host = URLComponents(string: address)?.host, !host.isEmpty else { return "" }
    if host.allSatisfy({ $0 == "." || $0.isNumber }) { return host }
    return String(host.prefix(while: { $0 != "." }))
  }

  static func valid(_ value: String) -> Bool {
    guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil else {
      return false
    }
    if socketPath(value) != nil { return true }
    let address = target(value)
    guard !address.contains(where: \.isWhitespace), let parts = URLComponents(string: address),
      let host = parts.host, !host.isEmpty, !host.hasPrefix("-"), parts.password == nil,
      parts.query == nil, parts.fragment == nil, !address.hasSuffix(":"),
      parts.port.map({ (1...65535).contains($0) }) ?? true
    else { return false }
    if parts.scheme == "https" {
      return parts.user == nil && (parts.path.isEmpty || parts.path == "/")
    }
    return parts.scheme == "ssh" && parts.path.isEmpty && parts.user?.hasPrefix("-") != true
  }
}

struct HostDraft: Identifiable {
  struct Address: Identifiable {
    let id = UUID()
    var value: String
  }
  let id = UUID()
  let original: Object
  let sourceHome: String
  var label: String
  var icon: String
  var addresses: [Address]
  var editing: Bool { !original.text("id").isEmpty }
  var macOnly: Bool {
    original.text("id").hasPrefix("mac:")
      || (!editing && endpoints.contains(where: HostEndpoint.isLocalRex))
  }
  var endpoints: [String] { addresses.map { HostEndpoint.normalized($0.value) } }
  var suggestion: String { HostEndpoint.name(endpoints.first ?? "") }
  var name: String {
    label.trimmingCharacters(in: .whitespacesAndNewlines).nonempty ?? (editing ? "" : suggestion)
  }
  var record: Object {
    var result = original
    result.removeValue(forKey: "source")
    result.removeValue(forKey: "updated_at")
    result["label"] = name
    result["endpoints"] = endpoints
    result["icon"] = icon.nonempty
    return result
  }
  var valid: Bool {
    !name.isEmpty && name.unicodeScalars.count <= 64
      && name.rangeOfCharacter(from: .controlCharacters) == nil
      && !addresses.isEmpty && endpoints.allSatisfy(HostEndpoint.valid)
  }
  init(_ record: Object = [:], sourceHome: String = "") {
    self.sourceHome = sourceHome
    original = record
    label = record.text("label")
    icon = record.text("icon")
    let list = record["endpoints"] as? [String] ?? []
    addresses = (list.isEmpty ? [""] : list).map { Address(value: $0) }
  }
}
