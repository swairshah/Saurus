import SwiftUI

struct ConfigurationIssue: Equatable {
  let host, source, message: String
  let isError: Bool

  var location: String { source.isEmpty ? host : "\(host) · \(source)" }
  static func parse(_ response: Object, host: String) -> [ConfigurationIssue] {
    guard response["error"] == nil, let payload = response["payload"] as? Object else {
      return [
        ConfigurationIssue(
          host: host, source: "",
          message: response.object("error").text("message").nonempty
            ?? "The server didn’t answer the reload request.", isError: true)
      ]
    }
    return payload.rows("diagnostics").compactMap { row in
      guard let text = row.text("message").nonempty else { return nil }
      return ConfigurationIssue(
        host: host, source: row.text("source"), message: text,
        isError: row.text("severity") != "warning")
    }
  }
}

// Collect replies in host order even if a remote reply arrives first.
// A timeout or disconnect completes only its original request.
@MainActor final class ConfigurationReload {
  private var waiting = Set<String>()
  private var issues = [String: [ConfigurationIssue]]()
  private var order = [String]()
  private weak var workspace: Workspace?
  private init(_ ws: Workspace) { workspace = ws }

  static func start(_ ws: Workspace) {
    guard ws.reloadingConfiguration == nil else { return }
    var seen = Set<String>()
    let targets = ws.hosts.filter { host in
      guard host.connected, host.bridge != nil else { return false }
      let endpoint = host.address.nonempty ?? host.id
      return seen.insert(endpoint).inserted
    }
    guard !targets.isEmpty else {
      ws.show("No connected servers to reload.")
      return
    }
    let reload = ConfigurationReload(ws)
    ws.reloadingConfiguration = reload
    reload.order = targets.map(\.id)
    reload.waiting = Set(reload.order)
    ws.configurationIssues = []
    for host in targets {
      let label = host.label
      let id = host.id
      let token = UUID().uuidString
      host.routes[token] = { [weak reload] response in
        reload?.finish(id, ConfigurationIssue.parse(response, host: label))
      }
      host.bridge?.send("server.config_reload", [:], id: token)
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak host, weak reload] in
        guard let reload, reload.waiting.contains(id) else { return }
        host?.routes.removeValue(forKey: token)
        reload.finish(id, ConfigurationIssue.parse([:], host: label))
      }
    }
  }

  private func finish(_ id: String, _ result: [ConfigurationIssue]) {
    guard let ws = workspace, ws.reloadingConfiguration === self, waiting.remove(id) != nil else {
      return
    }
    issues[id] = result
    guard waiting.isEmpty else { return }
    ws.reloadingConfiguration = nil
    ws.configurationIssues = order.flatMap { issues[$0] ?? [] }
    if let first = ws.configurationIssues.first(where: \.isError) ?? ws.configurationIssues.first {
      let others = ws.configurationIssues.count - 1
      let suffix = others > 0 ? " (+\(others) more)" : ""
      ws.show("\(first.location) · \(first.message)\(suffix)")
    } else {
      ws.show(
        order.count == 1
          ? "Configuration reloaded" : "Configuration reloaded on \(order.count) servers")
    }
  }
}

struct ReloadConfigurationRow: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    HStack {
      Button("Open init.lua") { ws.perform("config.edit") }
      Button("Reload") { ws.perform("config.reload") }
        .disabled(ws.reloadingConfiguration != nil)
        .help("Reload init.lua on connected servers")
      if ws.reloadingConfiguration != nil { ProgressView().controlSize(.small) }
    }.padding(.vertical, 9)
    ForEach(Array(ws.configurationIssues.enumerated()), id: \.offset) { _, issue in
      Divider()
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: issue.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
          .foregroundStyle(issue.isError ? Color.red : Color.orange)
          .frame(width: 15)
          .accessibilityLabel(issue.isError ? "Error" : "Warning")
        VStack(alignment: .leading, spacing: 3) {
          Text(issue.location).font(.system(size: 12, weight: .medium, design: .monospaced))
          Text(issue.message).font(.callout).foregroundStyle(.secondary).fixedSize(
            horizontal: false, vertical: true)
        }.textSelection(.enabled)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
    }
  }
}
