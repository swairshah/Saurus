import AppKit
import SwiftUI

// Go uses RFC 3339 with up to nine optional fractional digits.
func serverDate(_ value: String) -> Date? {
  try? Date(
    value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")))
}

struct ServerBuild: Equatable {
  let version: String
  let revision: String
  let timestamp: String
  let modified: Bool
  let api: ClosedRange<UInt32>?

  static let included: ServerBuild? = {
    guard let url = Bundle.main.url(forResource: "ServerVersion", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let value = try? JSONSerialization.jsonObject(with: data) as? Object
    else { return nil }
    return ServerBuild(value)
  }()

  init?(_ value: Object) {
    let label = value.text("rex_version").nonempty ?? value.text("version")
    guard !label.isEmpty, label.count <= 80, !label.contains(where: { $0.isNewline }) else {
      return nil
    }
    version = label
    let commit = value.text("commit")
    revision = (7...64).contains(commit.count) && commit.allSatisfy(\.isHexDigit) ? commit : ""
    modified = value["dirty"] as? Bool == true
    let date = value.text("built_at")
    timestamp = serverDate(date) == nil ? "" : date
    let lower = (value["api_min_revision"] ?? 0) as? Int
    if let lower, let min = UInt32(exactly: lower),
      let upper = value["api_revision"] as? Int, let max = UInt32(exactly: upper), min <= max
    {
      api = min...max
    } else {
      api = nil
    }
  }

  var label: String {
    version + (revision.isEmpty ? "" : " · " + revision.prefix(7)) + (modified ? " (modified)" : "")
  }
  var details: String {
    var parts = [label]
    if !timestamp.isEmpty { parts.append(timestamp) }
    if let api { parts.append("API \(api.lowerBound)–\(api.upperBound)") }
    return parts.joined(separator: " · ")
  }
}

struct ServerVersion {
  var connected: Bool
  var running: ServerBuild?
  var included: ServerBuild? = .included
  var server: LocalServer = .saurus

  var source: String {
    guard connected else { return "Offline" }
    if server == .rex { return "External server" }
    guard let running, let included else { return "Build unavailable" }
    if running.version != included.version
      || (!running.revision.isEmpty && !included.revision.isEmpty
        && running.revision != included.revision)
    {
      return "Different build"
    }
    // Older servers only reported their marketing version.
    guard !running.timestamp.isEmpty, !included.timestamp.isEmpty else { return "Build unknown" }
    return running == included ? "Included with this app" : "Different build"
  }
  var compatibility: String {
    guard connected, let a = running?.api, let b = included?.api else {
      return "API compatibility unknown"
    }
    return a.overlaps(b)
      ? "Compatible · API \(min(a.upperBound, b.upperBound))" : "Incompatible API versions"
  }
  var headline: String {
    server.title + (connected && running != nil ? " " + (running?.label ?? "") : "")
  }
  var summary: String { connected ? "\(source) · \(compatibility)" : source }
  @MainActor var report: String {
    let app = Updates.shared
    var lines = ["Saurus \(app.installed) (\(app.installedBuild))", server.title]
    if connected, let running { lines.append("Running \(running.details)") }
    if let included { lines.append("Included \(included.details)") }
    lines.append(summary)
    return lines.joined(separator: "\n")
  }
}

extension Workspace {
  var serverVersion: ServerVersion {
    ServerVersion(connected: local.connected, running: local.serverBuild, server: hostPreferences.localServer)
  }
  func readServerVersion() {
    guard let bridge = local.bridge else { return }
    let generation = local.connectionGeneration
    let id = UUID().uuidString
    local.routes[id] = { [weak self] message in
      guard let self, local.connected, local.connectionGeneration == generation else { return }
      local.serverBuild = ServerBuild(message.object("payload"))
      objectWillChange.send()
    }
    bridge.send("server.version", [:], id: id)
  }
}

struct ServerVersionSection: View {
  let version: ServerVersion
  let started: String

  var body: some View {
    Section("Server Version") {
      build(
        "Running", version.connected ? version.running : nil,
        placeholder: version.connected ? "Unavailable" : "Offline")
      build(version.server == .rex ? "Included Saurus Server" : "Included", version.included, placeholder: "Unavailable")
      if version.connected {
        LabeledContent("Build", value: version.source)
        LabeledContent("Compatibility", value: version.compatibility)
        if let date = serverDate(started) {
          LabeledContent(
            "Running since", value: date.formatted(date: .abbreviated, time: .shortened))
        }
      }
      Button("Copy Version Info") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(version.report, forType: .string)
      }
    }
  }
  private func build(_ title: String, _ value: ServerBuild?, placeholder: String) -> some View {
    LabeledContent(title) {
      VStack(alignment: .trailing, spacing: 3) {
        Text(value?.label ?? placeholder)
        if let stamp = value?.timestamp.nonempty,
          let date = serverDate(stamp)
        {
          Text(date.formatted(date: .abbreviated, time: .standard)).font(.caption)
        }
      }.textSelection(.enabled)
    }
  }
}
