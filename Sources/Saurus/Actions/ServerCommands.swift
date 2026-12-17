import AppKit
import SwiftUI

struct ForwardControls: View {
  @ObservedObject var manager = PortForwards.shared
  @ObservedObject var ws: Workspace
  var body: some View {
    Section("Port forwarding") {
      ForEach(manager.items) { item in
        HStack {
          Text(item.mapping).monospacedDigit()
          Spacer()
          if !item.ready {
            ProgressView().controlSize(.small)
          } else if !item.signIn {
            Button("Open") { manager.openURL(item, ws: ws) }
          }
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
  func forwardPort(_ args: Object, manager: PortForwards) {
    let h = host
    if let port = args["port"] as? Int {
      manager.start(h, local: args["local_port"] as? Int ?? port, remote: port, ws: self)
      return
    }
    guard h.connected, h.session != nil else {
      show("Select a connected session first.")
      return
    }
    let active = manager.items.filter { $0.hostID == h.id && !$0.signIn }
    palette = Palette(
      title: "Forward Port on \(h.label)",
      choices: active.map { item in
        Choice(
          id: item.id.uuidString, title: item.mapping, detail: "⌥↩ Close", icon: "network",
          run: { [weak self] in
            if let self { manager.openURL(item, ws: self) }
          })
      }, confirm: "Forward",
      accept: { [weak self, weak h] raw in
        guard let self, let h else { return }
        guard let target = ForwardDestination(raw) else {
          self.show("Enter a port, host:port or HTTP(S) URL.")
          return
        }
        manager.start(h, target: target, ws: self)
      }, placeholder: "Port, host:port or URL", allowsOther: true,
      optionReturn: { id in
        if let item = active.first(where: { $0.id.uuidString == id }) { manager.stop(item) }
      })
  }

  func closeForward(manager: PortForwards) {
    guard !manager.items.isEmpty else {
      show("No ports are forwarded from this app.")
      return
    }
    var choices = manager.items.map { item in
      Choice(
        id: item.id.uuidString, title: item.mapping, icon: "network.slash",
        run: { manager.stop(item) })
    }
    if choices.count > 1 {
      choices.append(
        Choice(
          id: "all", title: "Close All Port Forwards", icon: "xmark.circle",
          run: { manager.stopAll() }))
    }
    palette = Palette(title: "Close Port Forward", choices: choices)
  }

  func restartLocal() {
    guard !usesRex else {
      show("Manage Rex Server in Rex.")
      return
    }
    guard local.connected else {
      show("Saurus Server is offline.")
      return
    }
    let generation = local.connectionGeneration
    local.call(local.statusMethod) { [weak self] status in
      guard let self, !self.usesRex, self.local.connected,
        self.local.connectionGeneration == generation
      else { return }
      self.confirmRestart(ProgramRestorePreview(status))
    }
  }

  private func confirmRestart(_ preview: ProgramRestorePreview?) {
    let generation = local.connectionGeneration
    let alert = NSAlert()
    alert.messageText = "Restart Saurus Server on this Mac?"
    let notice = preview?.restartNotice ?? "The layout will reopen with new shells."
    alert.informativeText =
      "This ends all local shell processes and running jobs. Save your work before restarting.\n\n" + notice
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Restart Server").hasDestructiveAction = true
    if alert.runModal() == .alertSecondButtonReturn, !usesRex, local.connected,
      local.connectionGeneration == generation {
      local.call("server.stop")
    }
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
