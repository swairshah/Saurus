import AppKit

// Keep remote POSIX paths as strings. Constructing a file URL from a remote
// candidate can resolve a tilde or a symlink against this Mac.
enum PreviewLink: Hashable {
  case file(String)
  case web(URL)
  var value: String {
    switch self {
    case .file(let path): return path
    case .web(let url): return url.absoluteString
    }
  }
  var title: String {
    switch self {
    case .file(let path): return (path as NSString).lastPathComponent
    case .web(let url): return url.absoluteString
    }
  }
  var localURL: URL {
    switch self {
    case .file(let path): return URL(fileURLWithPath: path, isDirectory: false)
    case .web(let url): return url
    }
  }
  static func explicit(_ raw: String) -> Self? {
    guard let destination = OpenDestination.parse(raw, remote: false, policy: "never") else {
      return nil
    }
    switch destination {
    case .file(let url): return .file(url.path)
    case .web(let url): return .web(url)
    default: return nil
    }
  }
}

struct LinkSelection: Equatable {
  var links: [PreviewLink] = []
  var start = 0
  var underPointer: PreviewLink?
}

// Pointer hit testing, copy-mode wrapping and rectangular selection all
// measure columns in terminal cells, independent of the Swift string index.
enum TerminalCells {
  private static let wide = try! NSRegularExpression(
    pattern: #"[\p{ea=W}\p{ea=F}\p{Emoji_Presentation}\uFE0F]"#)

  static func width(_ character: Character) -> Int {
    guard !character.isASCII else { return 1 }
    let range = NSRange(location: 0, length: character.utf16.count)
    return wide.firstMatch(in: String(character), range: range) == nil ? 1 : 2
  }

  static func index(_ line: String, at cell: Int) -> Int {
    var x = 0
    for (i, character) in line.enumerated() {
      x += width(character)
      if x > cell { return i }
    }
    return line.count
  }
}

enum VisibleLinks {
  struct Candidate: Equatable {
    let link: PreviewLink
    let range: NSRange
  }
  static let token = try! NSRegularExpression(
    pattern: #""[^"\n]+"|'(?:'\\''|[^'\n])*'|(?:\\ |[^\s"<>`])+"#)
  static let location = try! NSRegularExpression(pattern: #":\d+(?::\d+)?:?$"#)
  static func unwrapped(_ raw: String) -> String {
    var name = raw.trimmingCharacters(in: CharacterSet(charactersIn: ",;!?"))
    if name.hasSuffix(".") { name.removeLast() }
    for (open, close) in [("(", ")"), ("[", "]"), ("{", "}")] {
      if name.hasPrefix(open) && name.hasSuffix(close) {
        name = String(name.dropFirst().dropLast())
      } else if name.hasPrefix(open) && !name.contains(close) {
        name.removeFirst()
      } else if name.hasSuffix(close) && !name.contains(open) {
        name.removeLast()
      }
    }
    return name
  }
  static func safeFile(_ path: String) -> Bool {
    guard !path.isEmpty, path.utf8.count <= 4096, !path.hasPrefix("//"),
      !path.hasSuffix("/"), !path.contains("://"), !path.hasPrefix("-"),
      path.rangeOfCharacter(from: .controlCharacters) == nil
    else { return false }
    let name = (path as NSString).lastPathComponent
    guard !["", ".", ".."].contains(name) else { return false }
    return !["/dev/", "/proc/", "/sys/", "/net/", "/Volumes/"].contains(where: path.hasPrefix)
  }

  static func scan(_ text: String) -> [Candidate] {
    let source = text as NSString
    var result: [Candidate] = []
    var words: [(String, NSRange)] = []
    func append(_ link: PreviewLink, _ range: NSRange) {
      result.append(Candidate(link: link, range: range))
    }
    for match in token.matches(in: text, range: NSRange(location: 0, length: source.length)).prefix(
      1500)
    {
      let range = match.range
      let raw = source.substring(with: range)
      if let previous = words.last?.1 {
        let gap = NSRange(
          location: NSMaxRange(previous), length: range.location - NSMaxRange(previous))
        if gap.length != 1 || source.substring(with: gap) != " " { words.removeAll() }
      }
      let quoted = raw.count > 1 && (raw.first == "'" || raw.first == "\"") && raw.last == raw.first
      var word =
        quoted ? String(raw.dropFirst().dropLast()) : unwrapped(raw)
      if word.contains("://") {
        if let link = PreviewLink.explicit(word) { append(link, range) }
        words.removeAll()
        continue
      }
      if !quoted {
        word = location.stringByReplacingMatches(
          in: word, range: NSRange(location: 0, length: word.utf16.count), withTemplate: "")
      }
      word = word.replacingOccurrences(of: "\\ ", with: " ").replacingOccurrences(
        of: "'\\''", with: "'")
      guard safeFile(word), !word.contains(":"),
        !["$", ">", "%", "➜", "❯", "|", "•", "="].contains(word)
      else {
        words.removeAll()
        continue
      }
      if quoted || word.hasPrefix("/") || word.hasPrefix("~/") || word.hasPrefix("./") {
        words.removeAll()
      }
      let ext = (word as NSString).pathExtension
      let standalone = word.contains("/") || word.hasPrefix(".") || quoted || !ext.isEmpty
      // Consider unquoted paths with spaces, longest first. Resolve them
      // against actual directory entries before suppressing shorter matches.
      if !quoted && (!ext.isEmpty || word.contains("/")) {
        for i in words.indices {
          let path = (words[i...].map { $0.0 } + [word]).joined(separator: " ")
          if safeFile(path) {
            append(.file(path), NSUnionRange(words[i].1, range))
          }
        }
      }
      if standalone { append(.file(word), range) }
      if quoted || raw.hasSuffix(",") || raw.hasSuffix(";") {
        words.removeAll()
      } else {
        words.append((word, range))
        if words.count > 8 { words.removeFirst() }
      }
    }
    return result
  }

  static func select(
    _ candidates: [Candidate], pointer: Int?, hovered: String?,
    resolve: (String) -> String?
  ) -> LinkSelection {
    var hits: [Candidate] = []
    for candidate in candidates {
      var link = candidate.link
      if case .file(let path) = link {
        guard let resolved = resolve(path) else { continue }
        link = .file(resolved)
      }
      if let last = hits.last, NSIntersectionRange(last.range, candidate.range).length > 0 {
        // A shorter fragment can itself exist. Prefer a full path starting at the same position.
        guard
          candidate.range.location <= last.range.location
            && candidate.range.length > last.range.length
        else { continue }
        while let item = hits.last, NSIntersectionRange(item.range, candidate.range).length > 0 {
          hits.removeLast()
        }
      }
      hits.append(Candidate(link: link, range: candidate.range))
    }
    var selection = LinkSelection()
    var seen = Set<PreviewLink>()
    for entry in hits {
      if seen.insert(entry.link).inserted { selection.links.append(entry.link) }
      if let pointer, NSLocationInRange(pointer, entry.range) {
        selection.underPointer = entry.link
      }
    }
    if let hovered, let explicit = PreviewLink.explicit(hovered) {
      if case .web = explicit {
        if !seen.contains(explicit) { selection.links.insert(explicit, at: 0) }
        selection.underPointer = explicit
      } else if case .file(let path) = explicit, let full = resolve(path) {
        let resolved = PreviewLink.file(full)
        if !seen.contains(resolved) { selection.links.insert(resolved, at: 0) }
        selection.underPointer = resolved
      }
    }
    if let chosen = selection.underPointer, let index = selection.links.firstIndex(of: chosen) {
      selection.start = index
    }
    return selection
  }

  static func local(
    _ candidates: [Candidate], directory: String?, pointer: Int? = nil, hovered: String? = nil
  ) -> LinkSelection {
    var cache = [String: String]()
    return select(candidates, pointer: pointer, hovered: hovered) { path in
      guard let directory, directory.hasPrefix("/"), safeFile(path) else { return nil }
      if let old = cache[path] { return old.nonempty }
      let name = (path as NSString).expandingTildeInPath
      let url = URL(
        fileURLWithPath: name, isDirectory: false,
        relativeTo: URL(fileURLWithPath: directory, isDirectory: true)
      ).standardizedFileURL
      guard safeFile(url.path),
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
      else {
        cache[path] = ""
        return nil
      }
      cache[path] = url.path
      return url.path
    }
  }
  static func candidates(_ text: String, directory: String?) -> [URL] {
    local(scan(text), directory: directory).links.map(\.localURL)
  }

  // Translate a terminal cell into a UTF-16 location for Foundation's ranges.
  static func location(in text: String, row: Int, column: Int, columns: Int) -> Int? {
    guard row >= 0, column >= 0, column < columns else { return nil }
    var y = 0
    var x = 0
    var index = 0
    for character in text {
      if character.isNewline {
        y += 1
        x = 0
      } else {
        let cells = TerminalCells.width(character)
        if x + cells > columns {
          y += 1
          x = 0
        }
        if y == row && (x..<(x + cells)).contains(column) { return index }
        x += cells
      }
      if y > row { return nil }
      index += character.utf16.count
    }
    return nil
  }
}

extension PreviewSource {
  func resolve(
    _ candidates: [VisibleLinks.Candidate], pointer: Int?, hovered: String?,
    completion: @escaping (LinkSelection) -> Void
  ) {
    guard connected, let h = host, let bridge = h.bridge else { return }
    if local {
      let dir = directory
      DispatchQueue.global(qos: .userInitiated).async {
        let links = VisibleLinks.local(
          candidates, directory: dir, pointer: pointer, hovered: hovered)
        DispatchQueue.main.async { if self.connected { completion(links) } }
      }
      return
    }

    // Ask the original pane about each directory once. Do not try the Mac
    // when the server cannot find a path, even for a file:// hyperlink.
    var directories = [String: Set<String>]()
    var ordered = [String]()
    func consider(_ link: PreviewLink) {
      guard case .file(let raw) = link, VisibleLinks.safeFile(raw) else { return }
      let (parent, name) = BrowserPath.query(raw)
      if directories[parent] == nil {
        guard ordered.count < 24 else { return }
        ordered.append(parent)
      }
      directories[parent, default: []].insert(name)
    }
    if let hovered, let link = PreviewLink.explicit(hovered) { consider(link) }
    if let pointer {
      for candidate in candidates where NSLocationInRange(pointer, candidate.range) {
        consider(candidate.link)
      }
    }
    for candidate in candidates { consider(candidate.link) }

    var paths = [String: [String: String]]()
    var pending = ordered.count
    func finish() {
      guard pending == 0, self.connected else { return }
      completion(
        VisibleLinks.select(candidates, pointer: pointer, hovered: hovered) { raw in
          let (dir, name) = BrowserPath.query(raw)
          return paths[dir]?[name]
        })
    }
    if ordered.isEmpty {
      finish()
      return
    }
    for parent in ordered {
      let names = directories[parent]!
      let token = UUID().uuidString
      h.routes[token] = { response in
        let data = response.object("payload")
        let base = data.text("path")
        if data.text("status") == "ok", base.hasPrefix("/") {
          for entry in data.rows("entries") {
            let name = entry.text("name")
            guard names.contains(name), entry["file"] as? Bool == true,
              entry["symlink"] as? Bool != true
            else { continue }
            let path = base + (base.hasSuffix("/") ? "" : "/") + name
            if VisibleLinks.safeFile(path) { paths[parent, default: [:]][name] = path }
          }
        }
        pending -= 1
        finish()
      }
      let args: Object = [
        "path": parent, "prefix": names.count == 1 ? names.first! : "", "files": true,
        "limit": 2000,
      ]
      bridge.send(
        "block.method", ["block_id": block, "method": "list_dir", "args": args], id: token)
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak h] in
        h?.routes.removeValue(forKey: token)?([:])
      }
    }
  }
}
