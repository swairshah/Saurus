import AppKit

enum TerminalLaunch {
  enum Placement {
    case tab
    case split(anchor: String, axis: String, side: String, ratio: Double)
    case floating([CGFloat])
  }

  // A shell can read its PTY before the next network round trip. Use the
  // renderer's actual cell pixels, never a point-size estimate or a zoomed pane.
  struct Cell {
    let width, height: Int
    let scale: CGFloat
    let font: String
    let points: Double

    func grid(content: CGSize) -> [String: Int]? {
      guard (1...65535).contains(width), (1...65535).contains(height), scale > 0,
        let pixelsWide = Int(exactly: (content.width * scale).rounded()),
        let pixelsHigh = Int(exactly: (content.height * scale).rounded())
      else { return nil }
      let columns = pixelsWide / width
      let rows = pixelsHigh / height
      guard (2...1024).contains(columns), (2...512).contains(rows) else { return nil }
      return ["columns": columns, "rows": rows, "cell_width_px": width, "cell_height_px": height]
    }
  }

  // A startup command is an argument vector. Parse grouping and escaping only.
  // Pass literal words (including dollar signs and glob characters) to the server.
  enum Issue: String, Error {
    case quote = "Finish the quoted argument in Terminal → Startup command."
    case escape = "Finish the escape in Terminal → Startup command."
    case executable = "Enter an executable in Terminal → Startup command."
    case invalid = "Remove the null character from Terminal → Startup command."
  }

  static func arguments(_ text: String) throws(Issue) -> [String] {
    var words: [String] = []
    var word = ""
    var started = false
    var quote: Character?
    var escaped = false
    for c in text {
      guard c != "\0" else { throw Issue.invalid }
      if escaped {
        if quote == "\"", !"\"\\$`".contains(c) { word.append("\\") }
        word.append(c)
        escaped = false
      } else if c == "\\", quote != "'" {
        escaped = true
        started = true
      } else if let delimiter = quote {
        if c == delimiter { quote = nil } else { word.append(c) }
      } else if c == "'" || c == "\"" {
        quote = c
        started = true
      } else if c.isWhitespace {
        if started {
          words.append(word)
          word = ""
          started = false
        }
      } else {
        word.append(c)
        started = true
      }
    }
    guard !escaped else { throw Issue.escape }
    guard quote == nil else { throw Issue.quote }
    if started { words.append(word) }
    if words.first == "" { throw Issue.executable }
    return words
  }

  static func issue(_ command: String) -> Issue? {
    do {
      _ = try arguments(command)
      return nil
    } catch { return error }
  }

  static func options(local: Bool, command: String, directory: String?) throws -> Object {
    var result: Object = [:]
    if let cwd = directory?.nonempty { result["cwd"] = cwd }
    guard local else { return result }
    var argv = try arguments(command)
    if !argv.isEmpty {
      if argv[0].hasPrefix("~/") { argv[0] = (argv[0] as NSString).expandingTildeInPath }
      result["command"] = argv
      result["shell"] = "none"
      result["login"] = false
    }
    return result
  }
}

extension Workspace {
  func terminalLayout(
    on host: Host, directory: String?, placement: TerminalLaunch.Placement = .tab
  ) -> Object? {
    do {
      var options = try TerminalLaunch.options(
        local: host === local, command: option("terminal.shell.command"), directory: directory)
      options["theme"] = terminalThemeArguments
      options["size"] = initialTerminalSize(on: host, placement: placement)
      return ["block": ["flavor": "com.superlogical.terminal.shell", "options": options]]
    } catch let issue as TerminalLaunch.Issue {
      show(issue.rawValue)
    } catch {
      show(error.localizedDescription)
    }
    return nil
  }

  func initialTerminalSize(on host: Host, placement: TerminalLaunch.Placement) -> [String: Int]? {
    guard let cell = launchCell, cell.points == size, cell.font == font,
      window?.backingScaleFactor == cell.scale, paneAreaSize.width > 0, paneAreaSize.height > 0
    else { return nil }
    let area = FloatingPlacement(size: paneAreaSize)
    let frame: CGSize
    let floating: Bool
    switch placement {
    case .tab:
      frame = paneAreaSize
      floating = false
    case .floating(let bounds):
      frame = area.frame(bounds).size
      floating = true
    case .split(let anchor, let axis, let side, let ratio):
      guard let layer = host.tabContaining(anchor)?.layers.first(where: {
        $0.blocks.contains { $0.id == anchor }
      }) else { return nil }
      floating = layer.floating
      let bounds = host.pendingLayerBounds[layer.id]?.bounds ?? layer.bounds
      let full = floating ? area.frame(bounds).size : paneAreaSize
      guard let pane = LayoutPart.newPane(
        in: layer.layout, anchor: anchor, axis: axis, side: side, ratio: ratio,
        size: full, gap: paneGap, pending: host.requestedRatios,
        balance: enabled("interface.splits_focus.autobalance"))
      else { return nil }
      frame = pane
    }
    let padding = panePadding
    let bar = scrollerStyle == .legacy ? TerminalScroller.width : 0
    let header = headers || floating || revealHeaders ? Pane.headerHeight : 0
    return cell.grid(content: CGSize(
      width: frame.width - 2 * CGFloat(padding.horizontal) - bar,
      height: frame.height - CGFloat(padding.top + padding.bottom) - header))
  }

  func directory(of id: String, on h: Host) -> String? {
    for session in h.sessions {
      for tab in session.tabs {
        if let b = tab.blocks.first(where: { $0.id == id }) { return b.cwd.nonempty }
      }
    }
    return nil
  }
}
