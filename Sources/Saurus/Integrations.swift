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
    ["claude": "Claude Code", "codex": "Codex", "opencode": "OpenCode", "pi": "Pi"][id] ?? id
  }
  var installed: Bool {
    items.contains { $0.state == "current" }
  }
  var complete: Bool {
    installed && items.allSatisfy { ["current", "unsupported"].contains($0.state) }
  }
  var editable: Bool { !items.contains { $0.state == "foreign" } }
  var names: Bool { items.contains { $0.sessionNaming == true } }
  var summary: String {
    if !editable { return "User managed" }
    if complete {
      return items.contains { $0.kind == "hook" && $0.state == "current" }
        ? "Skill and hooks installed" : "Shared skill installed"
    }
    if installed { return "Partially installed" }
    return detected ? "Available" : "Not detected"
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
  var enabled: Bool { agents.contains(where: \.installed) }
  var names: Bool { agents.contains(where: \.names) }
  var detected: [String] { agents.filter(\.detected).map(\.id) }

  // The same helper implements CLI and GUI edits. All writes first go
  // through a dry run and use the exact list of agents the user reviewed.
  private func call(_ args: [String]) async throws -> Report {
    let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    return try await Task.detached(priority: .userInitiated) {
      let task = Process()
      task.executableURL = executable
      task.arguments = ["skill"] + args + ["--json"]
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
      return try decoder.decode(Report.self, from: data)
    }.value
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
          lines.append("\nCodex, OpenCode and Pi share one skill.")
        }
        if install && paths.contains(where: { $0.hasSuffix(".json") }) {
          lines.append(
            "\nSession and prompt hooks add Saurus context inside Saurus terminals. They ignore prompt text."
          )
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
          "Teach Claude Code, Codex, OpenCode and Pi to use Saurus. Review the skill and hook locations before applying changes."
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
              Button(agent.complete ? "Remove…" : "Install…") {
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
    }.formStyle(.grouped).scrollContentBackground(.hidden).disabled(setup.busy)
      .task { await setup.refresh() }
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
