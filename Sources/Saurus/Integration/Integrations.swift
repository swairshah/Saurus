import SwiftUI

struct AgentSkill: Identifiable, Decodable {
  struct Item: Decodable {
    let kind, state: String
    let path: String?
    let sessionNaming: Bool?
  }
  let id: String
  let detected: Bool
  let items: [Item]
  var name: String {
    [
      "claude": "Claude Code", "codex": "Codex", "opencode": "OpenCode", "pi": "Pi",
      "agy": "Antigravity CLI",
    ][id] ?? id
  }
  var installed: Bool {
    items.contains { $0.state == "current" || $0.state == "outdated" }
  }
  var complete: Bool {
    installed && items.allSatisfy { ["current", "unsupported"].contains($0.state) }
  }
  var editable: Bool { !items.contains { $0.state == "foreign" } }
  var names: Bool { items.contains { $0.sessionNaming == true } }
  var needsUpdate: Bool { items.contains { $0.state == "outdated" } }
  var summary: String {
    if needsUpdate { return "Skill update available" }
    if !editable { return "User managed" }
    if complete {
      return items.contains { $0.kind == "hook" && $0.state == "current" }
        ? "Skill and hooks installed" : "Shared skill installed"
    }
    if installed { return "Partially installed" }
    return detected ? "Available" : "Not detected"
  }
}

struct BackgroundPlugins: Decodable {
  let configured, enabled: Bool
  let state: String
  let error: String?

  var canChange: Bool { enabled || (configured && state != "external") }
  var summary: String {
    switch state {
    case "running": return "Running with Saurus Server"
    case "starting": return "Starting…"
    case "retrying": return "Waiting to restart"
    case "external": return "A separate rexd process is running."
    default: return configured ? "Off" : "Run saurus rexd setup on this Mac first."
    }
  }
}

@MainActor final class AgentSetup: ObservableObject {
  struct Report: Decodable {
    struct Step: Decodable {
      let path: String?
      let change: String
    }
    let harnesses: [AgentSkill]?
    let steps: [Step]?
  }
  struct Preview {
    let arguments: [String]
    let summary: String
    var removing: Bool { arguments.first == "remove" }
  }
  @Published var agents: [AgentSkill] = []
  @Published var pending: Preview?
  @Published var busy = false
  @Published var notice = ""
  @Published var plugins: BackgroundPlugins?
  @Published var pluginIssue = ""
  @Published var updatingPlugins = false
  var enabled: Bool { agents.contains(where: \.installed) }
  var names: Bool { agents.contains(where: \.names) }
  var detected: [String] { agents.filter(\.detected).map(\.id) }

  private let executable: URL

  init(executable: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")) {
    self.executable = executable
  }

  private func invoke<T: Decodable>(_ args: [String], as type: T.Type) async throws -> T {
    let executable = self.executable
    return try await Task.detached(priority: .userInitiated) {
      let task = Process()
      task.executableURL = executable
      task.arguments = args + ["--json"]
      let pipe = Pipe()
      task.standardOutput = pipe
      task.standardError = pipe
      try task.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      task.waitUntilExit()
      guard task.terminationStatus == 0 else {
        throw NSError(
          domain: "Saurus", code: Int(task.terminationStatus),
          userInfo: [
            NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self).trimmingCharacters(
              in: .whitespacesAndNewlines)
          ])
      }
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      return try decoder.decode(type, from: data)
    }.value
  }

  private func call(_ args: [String]) async throws -> Report {
    try await invoke(["skill"] + args, as: Report.self)
  }

  func updatePlugins(enabled: Bool? = nil) async {
    guard !updatingPlugins else { return }
    updatingPlugins = true
    defer { updatingPlugins = false }
    pluginIssue = ""
    do {
      let operation = enabled.map { $0 ? "on" : "off" } ?? "status"
      plugins = try await invoke(["rexd", "background", operation], as: BackgroundPlugins.self)
      for _ in 0..<6 where plugins?.state == "starting" {
        try await Task.sleep(for: .milliseconds(300))
        plugins = try await invoke(["rexd", "background", "status"], as: BackgroundPlugins.self)
      }
    } catch is CancellationError {
      return
    } catch {
      if enabled == nil { plugins = nil }
      pluginIssue = error.localizedDescription
    }
  }
  func refresh() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do { agents = try await call(["status"]).harnesses ?? [] } catch {
      notice = error.localizedDescription
    }
  }
  func preview(_ install: Bool, ids: [String], naming: Bool) {
    guard !busy, !ids.isEmpty else { return }
    busy = true
    notice = ""
    var args = [install ? "setup" : "remove"] + ids.flatMap { ["--agent", $0] }
    if install { args.append("--session-naming=" + String(naming)) }
    Task {
      defer { busy = false }
      do {
        let changes = try await call(args + ["--dry-run"]).steps ?? []
        let paths = Set(
          changes.filter { ["removed", "created", "updated"].contains($0.change) }.compactMap(
            \.path))
        guard !paths.isEmpty else {
          notice = "Already up to date."
          return
        }
        var lines = paths.sorted().map(\.shortPath)
        if paths.contains(where: { $0.contains("/.agents/skills/") }) {
          lines.append("\nCodex, OpenCode, Pi and Antigravity CLI share this skill. Changes apply to all four.")
        }
        if install && paths.contains(where: { $0.hasSuffix(".json") }) {
          if ids.contains("agy") {
            lines.append("\nAntigravity CLI reads the current pane from the shell so resumed chats can move between panes.")
          }
          if ids.contains("claude") || ids.contains("codex") {
            lines.append("\nClaude Code and Codex receive the pane, tab and session IDs. Their startup hooks share the conversation ID with the local server for recovery.")
          }
          if ids.contains("codex") {
            lines.append("\nApprove new Codex hooks with /hooks in Codex.")
          }
        }
        pending = Preview(arguments: args, summary: lines.joined(separator: "\n"))
      } catch { notice = error.localizedDescription }
    }
  }
  func apply(_ preview: Preview) {
    guard !busy else { return }
    pending = nil
    busy = true
    Task {
      do {
        _ = try await call(preview.arguments)
        notice = "Agent integrations updated."
      } catch { notice = error.localizedDescription }
      busy = false
      await refresh()
    }
  }
}

extension Preferences {
  var integrations: some View {
    let setup = agentSetup
    return Form {
      Section("Coding Agents") {
        Toggle(
          "Integrate with available agents",
          isOn: Binding(
            get: { setup.enabled },
            set: { on in
              setup.preview(
                on, ids: on ? setup.detected : setup.agents.filter(\.installed).map(\.id),
                naming: setup.names)
            })
        )
        .disabled(!setup.enabled && setup.detected.isEmpty)
        Text(
          "Teach Claude Code, Codex, OpenCode, Pi and Antigravity CLI to use Saurus. Install the Claude Code hook to resume conversations after a server restart. Review the files before applying changes."
        )
        .font(.caption).foregroundStyle(.secondary)
        ForEach(setup.agents) { agent in
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text(agent.name)
              Text(agent.summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if agent.editable {
              Button(agent.complete ? "Remove…" : agent.needsUpdate ? "Update…" : "Install…") {
                setup.preview(!agent.complete, ids: [agent.id], naming: setup.names)
              }
            }
          }
        }
        if !setup.notice.isEmpty { Text(setup.notice).font(.callout) }
        if setup.busy { ProgressView().controlSize(.small) }
      }
      if setup.enabled {
        Section("Agent Behavior") {
          Toggle(
            "Let agents name sessions",
            isOn: Binding(
              get: { setup.names },
              set: { names in
                let ids = setup.agents.filter { $0.complete && $0.editable }.map(\.id)
                setup.preview(true, ids: ids, naming: names)
              }))
          Text("Let agents label unnamed sessions after the task they are working on.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      Section("Background Plugins") {
        if ws.usesRex {
          Text("Switch This Mac to Saurus Server to manage background plugins.")
        } else {
          Toggle(
            "Run rexd with Saurus Server",
            isOn: Binding(
              get: { setup.plugins?.enabled == true },
              set: { on in Task { await setup.updatePlugins(enabled: on) } }))
          .disabled(setup.plugins?.canChange != true || setup.updatingPlugins)
          HStack {
            Text(setup.plugins?.summary ?? (setup.updatingPlugins ? "Checking Saurus Server…" : "Unavailable"))
              .textSelection(.enabled)
            Spacer()
            if setup.updatingPlugins {
              ProgressView().controlSize(.small)
            } else {
              Button("Refresh") { Task { await setup.updatePlugins() } }
            }
          }
          if let issue = setup.pluginIssue.nonempty ?? setup.plugins?.error {
            Text(issue).font(.caption).foregroundStyle(.red).textSelection(.enabled)
          }
          Text("Run installed Lua scripts in the background, including rex-stack checkpoints and resume. Enable only plugins you trust.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }.formStyle(.grouped).scrollContentBackground(.hidden).disabled(setup.busy)
      .task { await setup.refresh() }
      .task(id: ws.usesRex) { if !ws.usesRex { await setup.updatePlugins() } }
      .alert(
        "Update agent integrations?",
        isPresented: Binding(
          get: { setup.pending != nil }, set: { if !$0 { setup.pending = nil } }),
        presenting: setup.pending
      ) { preview in
        Button("Cancel", role: .cancel) {}
        Button(preview.removing ? "Remove" : "Apply") { setup.apply(preview) }
      } message: { preview in
        Text(preview.summary)
      }
  }
}
