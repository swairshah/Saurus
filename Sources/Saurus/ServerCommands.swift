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
