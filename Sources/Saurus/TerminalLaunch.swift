import Foundation

// A startup command is an argument vector. Parse grouping and escaping only.
// Pass literal words (including dollar signs and glob characters) to the server.
enum TerminalLaunch {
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
  func terminalLayout(on host: Host, directory: String?) -> Object? {
    do {
      let options = try TerminalLaunch.options(
        local: host === local, command: option("terminal.shell.command"), directory: directory)
      return ["block": ["flavor": "com.superlogical.terminal.shell", "options": options]]
    } catch let issue as TerminalLaunch.Issue {
      show(issue.rawValue)
    } catch {
      show(error.localizedDescription)
    }
    return nil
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
