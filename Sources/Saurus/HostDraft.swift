import Foundation

enum HostEndpoint {
  static var localRex: String {
    "unix://" + NSHomeDirectory() + "/Library/Application Support/rex/server.sock"
  }

  static func normalized(_ raw: String) -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.contains("://"), !value.contains("@"),
      let url = URLComponents(string: "https://" + value),
      url.host?.lowercased().hasSuffix(".ts.net") == true
    else { return value }
    return "https://" + (value.hasSuffix("/") ? String(value.dropLast()) : value)
  }

  static func name(_ value: String) -> String {
    if value.removingPercentEncoding == localRex { return "Rex on This Mac" }
    if value.hasPrefix("unix:///") {
      return (String(value.dropFirst(7)) as NSString).deletingLastPathComponent.components(
        separatedBy: "/"
      ).last ?? ""
    }
    let address = value.contains("://") ? value : "ssh://" + value
    guard let host = URLComponents(string: address)?.host, !host.isEmpty else { return "" }
    if host.allSatisfy({ $0 == "." || $0.isNumber }) { return host }
    return String(host.prefix(while: { $0 != "." }))
  }

  static func valid(_ value: String) -> Bool {
    guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil else {
      return false
    }
    if value.hasPrefix("unix:///") { return value.count > 8 }
    let address = value.contains("://") ? value : "ssh://" + value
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
      || (!editing && endpoints.contains { $0.removingPercentEncoding == HostEndpoint.localRex })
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
