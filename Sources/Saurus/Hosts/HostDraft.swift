import Foundation
import Network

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
