import Foundation

extension Palette {
  private static let symbols = [
    "document": "doc", "folder": "folder", "branch": "arrow.triangle.branch",
    "terminal": "terminal", "code": "chevron.left.forwardslash.chevron.right",
    "server": "server.rack", "database": "cylinder", "package": "shippingbox",
    "globe": "globe", "link": "link", "person": "person", "tag": "tag",
    "clock": "clock", "star": "star", "gear": "gear", "plus": "plus",
  ]

  static func question(
    kind: String, options: Object, requestID: String, hostID: String,
    sender: String, reply: @escaping (Object) -> Void
  ) -> Palette? {
    guard let name = options.text("title").nonempty else { return nil }
    let many = options["multiple"] as? Bool == true
    let other = options["allow_other"] as? Bool == true
    let label = options.text("confirm").nonempty ?? (many ? "Continue" : "")
    var p = Palette(
      title: sender.isEmpty ? name : sender + " · " + name,
      text: options.text("value"), confirm: label,
      cancel: { reply(["cancelled": true]) },
      placeholder: options.text("placeholder"),
      requestID: requestID, promptHostID: hostID)
    if kind == "input" {
      p.accept = { reply(["text": $0]) }
      return p
    }
    guard kind == "pick", !(other && many), let items = options["items"] as? [Any],
      items.count <= 2000
    else { return nil }
    var seen = Set<String>()
    for item in items {
      let o = item as? Object ?? [:]
      let key = item as? String ?? o.text("id")
      guard !key.isEmpty, seen.insert(key).inserted else { return nil }
      if many && o["selected"] as? Bool == true { p.checked.insert(key) }
      p.choices.append(
        Choice(
          id: key, title: o.text("title").nonempty ?? key,
          detail: o.text("detail"), icon: symbols[o.text("icon")] ?? "",
          subtitle: o.text("subtitle"), run: { reply(["ids": [key]]) }))
    }
    if many { p.multiple = { reply(["ids": $0]) } }
    if other {
      p.allowsOther = true
      p.accept = { reply(["text": $0]) }
    }
    return p
  }
  func submitIssue(_ value: String) -> String? {
    renameTarget == nil ? nil : RenameTarget.issue(value)
  }
  func submitLabel(_ value: String) -> String {
    if let target = renameTarget {
      if let issue = submitIssue(value) { return issue }
      return RenameTarget.clean(value).isEmpty ? target.reset : target.title
    }
    return confirm.nonempty ?? "Use \"\(value)\""
  }
  func visibleChoices(_ text: String) -> [Choice] {
    let query = text.lowercased().split(whereSeparator: \.isWhitespace)
    var matches = choices
    if !query.isEmpty {
      let needle = query.joined(separator: " ")
      func rank(_ title: String) -> Int {
        let name = title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        return name == needle ? 0 : name.hasPrefix(needle) ? 1 : name.contains(needle) ? 2 : 3
      }
      matches = choices.filter { item in
        let haystack = [item.title, item.subtitle, item.detail, item.keywords].joined(
          separator: " "
        )
        return ActionSearch.matches(query, in: haystack)
      }
      if requestID.isEmpty { matches.sort { rank($0.title) < rank($1.title) } }
    }
    if allowsOther, !text.isEmpty, let accept {
      matches.append(
        Choice(id: "", title: submitLabel(text), icon: "return", run: { accept(text) }))
    }
    return matches
  }
}
