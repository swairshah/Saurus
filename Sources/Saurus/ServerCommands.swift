import AppKit
import SwiftUI

@MainActor final class PortForwards: ObservableObject {
  static let shared = PortForwards()
  struct Entry: Identifiable {
    let id = UUID()
    let host, hostID: String
    let local, remote: Int
    let task: Process
    var mapping: String { "localhost:\(local) → \(host):\(remote)" }
  }
  @Published private(set) var items = [Entry]()
  func restore(_ host: Host, ws: Workspace) {
    guard host.connected, host.session != nil else { return }
    for port in ws.hostPreferences.ports(host.record) {
      if !items.contains(where: { $0.hostID == host.id && $0.local == port && $0.remote == port }) {
        start(host, local: port, remote: port, ws: ws)
      }
    }
  }
  func start(_ host: Host, local: Int, remote: Int, ws: Workspace) {
    guard let sid = host.session?.id, host.connected else {
      ws.show("Select a connected session first.")
      return
    }
    guard (1...65535).contains(local), (1...65535).contains(remote) else {
      ws.show("Use port numbers from 1 through 65535.")
      return
    }
    guard !items.contains(where: { $0.local == local }) else {
      ws.show("Port \(local) is already forwarded.")
      return
    }
    let task = Process()
    let entry = Entry(host: host.label, hostID: host.id, local: local, remote: remote, task: task)
    task.executableURL =
      ws.helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    var args = [String]()
    if !host.address.isEmpty {
      args = ["-S", host.address.contains("://") ? host.address : "ssh://" + host.address]
    }
    task.arguments =
      args + ["forward", "new", "-s", sid, "-L", "127.0.0.1:\(local):127.0.0.1:\(remote)"]
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    let errors = Pipe()
    task.standardError = errors
    task.terminationHandler = { [weak self, weak ws] child in
      let error = String(
        decoding: errors.fileHandleForReading.readDataToEndOfFile().suffix(512), as: UTF8.self)
      DispatchQueue.main.async {
        guard let self, let i = self.items.firstIndex(where: { $0.id == entry.id }) else { return }
        self.items.remove(at: i)
        ws?.show(
          error.trimmingCharacters(in: .whitespacesAndNewlines).nonempty
            ?? "Closed \(entry.mapping)")
      }
    }
    do {
      if !host.address.isEmpty
        && (host.address.hasPrefix("ssh://") || !host.address.contains("://"))
      {
        task.environment = try SSHAgent(ws.prefs).environment(
          for: host.address, base: ProcessInfo.processInfo.environment)
      }
      try task.run()
      items.append(entry)
      ws.show("Starting forward  \(entry.mapping)")
    } catch { ws.show(error.localizedDescription) }
  }
  func stop(_ entry: Entry) {
    items.removeAll { $0.id == entry.id }
    if entry.task.isRunning { entry.task.terminate() }
  }
  func stop(hostID: String) {
    for item in items where item.hostID == hostID { stop(item) }
  }
  func stopAll() { for entry in items { stop(entry) } }
}

struct ForwardControls: View {
  @ObservedObject var manager = PortForwards.shared
  @ObservedObject var ws: Workspace
  var body: some View {
    Section("Port forwarding") {
      ForEach(manager.items) { item in
        HStack {
          Text(item.mapping).monospacedDigit()
          Spacer()
          Button("Close") { manager.stop(item) }
        }
      }
      Button("Forward Port…") {
        SettingsPanel.window?.close()
        ws.perform("client.host.forward_port")
      }
    }
  }
}
extension Workspace {
  func forwardPort(_ args: Object) {
    let h = host
    let install: (String) -> Void = { raw in
      let fields = raw.split(separator: ":", omittingEmptySubsequences: false)
      guard (1...2).contains(fields.count), let first = fields.first, let last = fields.last,
        let l = Int(first), let r = Int(last)
      else {
        self.show("Enter a port or a pair such as 8080:3000.")
        return
      }
      PortForwards.shared.start(h, local: l, remote: r, ws: self)
    }
    if let port = args["port"] as? Int {
      install("\(args["local_port"] as? Int ?? port):\(port)")
    } else {
      input("Local port → \(h.label) port", value: "8080:3000", confirm: "Forward", accept: install)
    }
  }
  func closeForward() {
    let manager = PortForwards.shared
    if manager.items.isEmpty {
      show("No ports are forwarded from this app.")
      return
    }
    palette = Palette(
      title: "Close Port Forward",
      choices: manager.items.map { item in
        Choice(
          id: item.id.uuidString, title: item.mapping, icon: "network.slash",
          run: { manager.stop(item) })
      })
  }
  func restartLocal() {
    let alert = NSAlert()
    alert.messageText = "Restart Saurus Server on this Mac?"
    alert.informativeText =
      "This ends all local shell processes and running jobs. The layout will reopen with new shells. Save your work before restarting."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Restart Server").hasDestructiveAction = true
    if alert.runModal() == .alertSecondButtonReturn { local.call("server.stop") }
  }
  func showPermissions() {
    local.call("server.apple.privacy_status") { [weak self] data in
      let choices = data.rows("services").map { item in
        let screen = item.text("service") == "screen_capture"
        let path = screen ? "Privacy_ScreenCapture" : "Privacy_Accessibility"
        return Choice(
          id: path, title: screen ? "Screen Recording" : "Accessibility",
          detail: item.text("status").capitalized, icon: "lock.shield",
          run: {
            if let url = URL(
              string: "x-apple.systempreferences:com.apple.preference.security?" + path)
            {
              NSWorkspace.shared.open(url)
            }
          })
      }
      self?.palette = Palette(title: "Saurus Server Permissions", choices: choices)
    }
  }
}
