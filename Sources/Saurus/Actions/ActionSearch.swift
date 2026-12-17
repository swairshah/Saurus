import Foundation

// Public Mac action names and search aliases are part of command discovery.
// Setting rows can keep a shorter label where the section supplies context.
struct ActionSearch: Decodable {
  let name: String
  let title: String?
  let keywords: String
  let help: String?

  static let entries: [ActionSearch] = {
    guard let url = Bundle.module.url(forResource: "ActionSearch", withExtension: "json") else {
      Log.actions.error("ActionSearch.json is missing from the resource bundle")
      return []
    }
    do {
      return try JSONDecoder().decode([ActionSearch].self, from: Data(contentsOf: url))
    } catch {
      Log.actions.error("Could not load ActionSearch.json: \(Log.kind(error), privacy: .public)")
      return []
    }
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

  // Only the command and session pickers support abbreviated titles. Keep
  // matching literal in Lua prompts, settings and shortcut searches.
  struct Query {
    typealias Score = (tier: Int, cost: Int, length: Int)
    let tokens: [Substring]
    let needle: String
    var isEmpty: Bool { tokens.isEmpty }

    init(_ text: String) {
      tokens = text.lowercased().split(whereSeparator: \.isWhitespace)
      needle = tokens.joined(separator: " ")
    }

    func score(_ title: String, context: @autoclosure () -> String) -> Score? {
      if isEmpty { return (0, 0, 0) }
      let tier = ActionSearch.rank(title, needle: needle, tokens: tokens)
      if tier < 4 { return (tier, 0, title.count) }
      // Keep aliases, paths and host names searchable, but never build
      // initials from unrelated fields or the letters of a long path.
      if ActionSearch.matches(tokens, in: title + " " + context()) { return (4, 0, 0) }
      guard tokens.count == 1 else { return nil }
      let name = title.lowercased()
      var remaining = name[...]
      var cost = 0
      for character in needle {
        guard let hit = remaining.firstIndex(of: character) else { return nil }
        let skipped = remaining.distance(from: remaining.startIndex, to: hit)
        if remaining.startIndex == name.startIndex {
          // Prefer the N in “Next Tab” to one inside “Rename Tab”.
          let boundary = hit == name.startIndex || !name[name.index(before: hit)].isLetter
          cost += skipped + (boundary ? 0 : 8)
        } else {
          cost += skipped * 2
        }
        remaining = remaining[remaining.index(after: hit)...]
      }
      return (5, cost, name.count)
    }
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
