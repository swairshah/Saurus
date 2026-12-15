import Foundation
import SwiftUI

struct SSHAgent: Equatable, Sendable {
  static let choices = [
    "system", "secretive", "1password", "bitwarden", "yubikey_agent", "gpg_agent", "custom",
  ]
  static let titles = [
    "system": "System", "secretive": "Secretive", "1password": "1Password",
    "bitwarden": "Bitwarden", "yubikey_agent": "YubiKey Agent", "gpg_agent": "GPG Agent",
    "custom": "Custom",
  ]
  let name: String
  let path: String?
  init(
    _ settings: [String: String], home: String = NSHomeDirectory(),
    exists: (String) -> Bool = FileManager.default.fileExists(atPath:)
  ) {
    let custom = settings["remote_hosts.ssh.custom_path"] ?? ""
    name = settings["remote_hosts.ssh.agent"] ?? (custom.isEmpty ? "system" : "custom")
    let paths: [String]
    switch name {
    case "system":
      path = nil
      return
    case "secretive":
      paths = [home + "/Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/socket.ssh"]
    case "1password":
      paths = [
        home + "/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock",
        home + "/.1password/agent.sock",
      ]
    case "bitwarden":
      paths = [
        home + "/.bitwarden-ssh-agent.sock",
        home + "/Library/Containers/com.bitwarden.desktop/Data/.bitwarden-ssh-agent.sock",
      ]
    case "yubikey_agent":
      paths = ["/opt/homebrew/var/run/yubikey-agent.sock", "/usr/local/var/run/yubikey-agent.sock"]
    case "gpg_agent": paths = [home + "/.gnupg/S.gpg-agent.ssh"]
    case "custom": paths = [custom.hasPrefix("~/") ? home + custom.dropFirst() : custom]
    default:
      path = ""
      return
    }
    path = paths.count > 1 ? (paths.first(where: exists) ?? paths[0]) : paths[0]
  }

  struct InvalidPath: LocalizedError {
    var errorDescription: String? { "Choose an absolute SSH agent socket path in Remote Hosts." }
  }
  func environment(for address: String, base: [String: String]) throws -> [String: String]? {
    guard !address.isEmpty, address.hasPrefix("ssh://") || !address.contains("://") else {
      return nil
    }
    var env = base
    env["SAURUS_SSH_BATCH"] = "1"
    env.removeValue(forKey: "SAURUS_SSH_AGENT_SOCKET")
    if let path {
      guard path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil else {
        throw InvalidPath()
      }
      env["SSH_AUTH_SOCK"] = path
      env["SAURUS_SSH_AGENT_SOCKET"] = path
    }
    return env
  }

  // Only run when the user requests a status check. Retain no key metadata.
  func status() -> String {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-add")
    proc.arguments = ["-l"]
    proc.standardInput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    let output = Pipe()
    proc.standardOutput = output
    do {
      proc.environment = try environment(
        for: "ssh://local", base: ProcessInfo.processInfo.environment)
      try proc.run()
    } catch { return error.localizedDescription }
    DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
      if proc.isRunning { proc.terminate() }
    }
    var count = 0
    while true {
      let bytes = output.fileHandleForReading.availableData
      if bytes.isEmpty { break }
      count += bytes.lazy.filter { $0 == 10 }.count
    }
    proc.waitUntilExit()
    switch proc.terminationStatus {
    case 0: return count == 1 ? "1 key" : "\(count) keys"
    case 1: return "No keys available"
    default: return "Agent unavailable"
    }
  }
}

struct SSHSettings: View {
  @ObservedObject var ws: Workspace
  @State private var result = ""
  @State private var checking = false
  var body: some View {
    let selection = SSHAgent(ws.prefs)
    Section("SSH") {
      ForEach(preferences.filter { $0.id.hasPrefix("remote_hosts.ssh.") }) { p in
        if p.id.hasSuffix(".agent") || selection.name == "custom" { PreferenceRow(ws: ws, item: p) }
      }
      if let path = selection.path, selection.name != "custom" {
        Text(path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
      }
      HStack {
        Text("SSH agent status")
        Spacer()
        if checking {
          ProgressView().controlSize(.small)
        } else if !result.isEmpty {
          Text(result).foregroundStyle(.secondary)
        }
        Button(result.isEmpty ? "Check" : "Check Again") {
          result = ""
          checking = true
          Task {
            let message = await Task.detached { selection.status() }.value
            if selection == SSHAgent(ws.prefs) { result = message }
            checking = false
          }
        }.disabled(checking)
      }.onChange(of: selection) { _, _ in result = "" }
      Text(
        "Applies to new SSH connections and port forwards. System uses your OpenSSH configuration."
      ).font(.caption).foregroundStyle(.secondary)
    }
  }
}
