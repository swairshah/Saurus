import Foundation

enum RenameTarget {
  case session(String)
  case tab(String)
  case pane(String)

  var title: String {
    switch self {
    case .session: "Rename Session"
    case .tab: "Rename Tab"
    case .pane: "Rename Pane"
    }
  }

  var reset: String {
    if case .session = self { return "Restore Default Name" }
    return "Restore Default Title"
  }

  static func clean(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func issue(_ text: String) -> String? {
    let scalars = clean(text).unicodeScalars
    if scalars.count > 128 { return "Use at most 128 characters" }
    if scalars.contains(where: { $0.properties.generalCategory == .control }) {
      return "Remove control characters"
    }
    return nil
  }

  // Resolve the original ID again on submit. Focus, tab order and even the
  // session that owns a pane can change while the palette is open.
  @MainActor func resolve(on host: Host) -> (method: String, params: Object, value: String)? {
    switch self {
    case .session(let id):
      guard let session = host.sessions.first(where: { $0.id == id }) else { return nil }
      return ("session.set_label", ["session_id": id], session.label)
    case .tab(let id):
      for session in host.sessions {
        if let tab = session.tabs.first(where: { $0.id == id }),
          !tab.blocks.allSatisfy({ host.closingBlocks.contains($0.id) })
        {
          return ("session.set_window_label", ["session_id": session.id, "window_id": id], tab.label)
        }
      }
    case .pane(let id):
      guard !host.closingBlocks.contains(id) else { return nil }
      for session in host.sessions {
        for tab in session.tabs {
          if let pane = tab.blocks.first(where: { $0.id == id }) {
            return ("session.set_block_label", ["session_id": session.id, "block_id": id], pane.label)
          }
        }
      }
    }
    return nil
  }
}

extension Workspace {
  func rename(_ target: RenameTarget, on h: Host, to label: String? = nil) {
    guard h.connected, let initial = target.resolve(on: h) else { return }
    let generation = h.connectionGeneration
    let save: (String) -> Void = { [weak self, weak h] text in
      guard let self, let h, h.connected, generation == h.connectionGeneration,
        self.hosts.contains(where: { $0 === h }), let current = target.resolve(on: h)
      else { return }
      if let issue = RenameTarget.issue(text) {
        self.show(issue)
        return
      }
      var args = current.params
      args["label"] = RenameTarget.clean(text)
      h.call(current.method, args)
    }
    if let label {
      save(label)
    } else {
      palette = Palette(
        title: target.title, text: initial.value, confirm: target.title, accept: save,
        renameTarget: target)
    }
  }
}

struct TerminalTitle: Equatable {
  let name, path: String
  var text: String { path.isEmpty ? name : name + " " + path }

  init(name: String, path: String = "") {
    self.name = name
    self.path = path
  }
}

extension Workspace {
  func displayTitle(_ block: Block) -> TerminalTitle {
    if let label = block.label.nonempty { return TerminalTitle(name: label) }
    let preferProgram = enabled("terminal.titles.prefer_generated")
    let name = preferProgram ? (block.program.nonempty ?? block.name) : block.name
    let path = block.cwd.shortPath
    return TerminalTitle(name: name, path: name.contains(path) ? "" : path)
  }

  func displayTitle(_ tab: Tab) -> TerminalTitle {
    if let label = tab.label.nonempty { return TerminalTitle(name: label) }
    guard let block = tab.focused else { return TerminalTitle(name: "Terminal") }
    return displayTitle(block)
  }
}
