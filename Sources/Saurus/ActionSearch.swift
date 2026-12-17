import Foundation

// Public Mac action names and search aliases are part of command discovery.
// Setting rows can keep a shorter label where the section supplies context.
struct ActionSearch: Decodable {
  let name: String
  let title: String?
  let keywords: String
  let help: String?

  static let entries: [ActionSearch] = {
    guard let url = Bundle.module.url(forResource: "ActionSearch", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let entries = try? JSONDecoder().decode([ActionSearch].self, from: data)
    else { return [] }
    return entries
  }()
  static let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
  private static let order = Dictionary(uniqueKeysWithValues: entries.enumerated().map {
    ($0.element.name, $0.offset)
  })

  static func ordered(_ descriptors: [Object]) -> [Object] {
    descriptors.sorted { (order[$0.text("name")] ?? .max) < (order[$1.text("name")] ?? .max) }
  }

  static func terms(_ id: String, label: String) -> String {
    guard let entry = byName[id] else { return id }
    return [id, label, entry.title, entry.keywords, entry.help].compactMap { $0 }.joined(separator: " ")
  }

  static func matches(_ tokens: [Substring], in text: String) -> Bool {
    let haystack = text.lowercased()
    return tokens.allSatisfy { haystack.contains($0) }
  }

  static func rank(_ title: String, needle: String, tokens: [Substring]) -> Int {
    let name = title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "…"))
    if name == needle { return 0 }
    if name.hasPrefix(needle) { return 1 }
    if name.contains(needle) { return 2 }
    return tokens.allSatisfy { name.contains($0) } ? 3 : 4
  }

  // Session initials need not be contiguous. Prefer compact matches near
  // the start of a name, after all direct substring and word matches.
  static func fuzzyCost(_ query: String, in title: String) -> Int? {
    var remaining = title.lowercased()[...]
    var cost = 0
    for character in query where !character.isWhitespace {
      guard let hit = remaining.firstIndex(of: character) else { return nil }
      cost += remaining.distance(from: remaining.startIndex, to: hit)
      remaining = remaining[remaining.index(after: hit)...]
    }
    return cost
  }
}

extension Preference {
  func matchesSearch(_ query: String) -> Bool {
    var terms = ActionSearch.terms(action, label: title)
    if id == Preference.animateBlocked.id {
      terms += " bounce bouncing scroll marquee message animation failed program icon"
    }
    return ActionSearch.matches(query.lowercased().split(whereSeparator: \.isWhitespace),
                                in: terms + " " + group + " " + category)
  }
}
