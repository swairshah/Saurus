import AppKit
import SwiftUI

struct ServerPanel: View {
  @ObservedObject var ws: Workspace
  @ObservedObject var settings: LocalServerSettings
  var status: Object { settings.status }
  @State private var confirmMembers = false
  @State private var name = "saurus"
  @State private var confirmEnable = false
  @State private var showAddress = false
  @State private var confirmRemoval = ""
  var tail: Object { status.object("tailscale") }
  var pairing: Object { status.object("pairing") }
  var endpoint: String { tail.object("https").text("url") }
  var running: Bool { tail.text("state") == "running" }
  func send(_ op: String, _ args: Object = [:]) {
    settings.send(op, args, on: ws.local)
  }
  func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  var body: some View {
    Form {
      Section("This Mac") {
        LocalServerPicker(current: ws.hostPreferences.localServer)
      }
      Section("Current connection") {
        LabeledContent(
          ws.local.connected ? "Connected to" : "Waiting for",
          value: ws.hostPreferences.localServer.title)
        LabeledContent("Sessions", value: "\(ws.local.sessions.count)")
        Button("Copy Server Address") { copy(settings.policy.endpoint) }
          .disabled(!ws.local.connected || settings.policy.endpoint.isEmpty)
        if ws.usesRex {
          Text("Manage Rex Server in Rex. The saurus CLI still defaults to Saurus Server.")
            .font(.callout).foregroundStyle(.secondary)
        } else {
          Button("Pair Device with QR Code…") { showAddress = true }
            .sheet(isPresented: $showAddress) { PairDeviceSheet(ws: ws, settings: settings) }
          Button("Restart Saurus Server…") { ws.restartLocal() }
        }
      }
      if !ws.usesRex, let preview = ProgramRestorePreview(status), !preview.entries.isEmpty {
        Section("Session Restore") {
          ForEach(preview.entries) { entry in
            let session = ws.local.sessions.first { $0.id == entry.session }
            let tabIndex = session?.tabs.firstIndex { $0.blocks.contains { $0.id == entry.id } }
            let tabLabel = tabIndex.map { session?.tabs[$0].label.nonempty ?? "Tab \($0 + 1)" }
            HStack(spacing: 10) {
              Image(systemName: entry.ready ? "checkmark.circle" : "exclamationmark.circle")
                .foregroundStyle(entry.ready ? Color.accentColor : Color.secondary)
              VStack(alignment: .leading, spacing: 3) {
                Text([entry.name, session?.label.nonempty, tabLabel].compactMap { $0 }.joined(separator: " · "))
                  .lineLimit(1)
                Text(entry.detail).font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              if tabIndex != nil, session?.label != "Quick Terminal" {
                Button("Show Pane") {
                  if entry.showPane(in: ws) { SettingsPanel.window?.close() }
                }
              }
            }
          }
          Text("After a server restart, supported programs can reopen their saved sessions. Save your work before restarting.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      ServerVersionSection(version: ws.serverVersion, started: status.text("started_at"))
      if !ws.usesRex { sharing }
    }.formStyle(.grouped).scrollContentBackground(.hidden)
      .task { await settings.watch(ws.local) }
  }

  @ViewBuilder private var sharing: some View {
    Group {
      Section("Built-in Tailscale") {
        let state = tail.text("state")
        LabeledContent("Status", value: state.replacingOccurrences(of: "_", with: " ").capitalized)
        TextField("Device name", text: $name)
        if state == "disabled" {
          Text(
            "Enable a private HTTPS address for this server. Your own Tailscale devices can control its terminals and run commands as you."
          ).font(.callout).foregroundStyle(.secondary)
          Button("Enable Tailscale…") { confirmEnable = true }
            .confirmationDialog(
              "Allow shell access from your Tailscale devices?", isPresented: $confirmEnable
            ) {
              Button("Enable Tailscale") {
                send("tailscale.enable", ["hostname": name, "allow_tailnet_members": false])
              }
              Button("Cancel", role: .cancel) {}
            }
        } else if !state.isEmpty {
          if let login = tail.object("account").text("login_name").nonempty {
            LabeledContent("Account", value: login)
          }
          if let url = URL(string: tail.text("auth_url")), url.scheme == "https" {
            Link("Sign In to Tailscale", destination: url)
          } else if !running {
            Button("Request Sign-In Link") { send("tailscale.login") }
          }
          if let network = tail.text("tailnet_name").nonempty {
            LabeledContent("Tailnet", value: network)
          }
          Toggle(
            "Allow tailnet members",
            isOn: Binding(
              get: { settings.policy.members },
              set: { value in
                if value {
                  confirmMembers = true
                } else {
                  settings.change(.members, to: false, on: ws.local)
                }
              }
            )
          ).disabled(!settings.policy.active || settings.changing || !ws.local.connected)
            .confirmationDialog(
              "Allow other tailnet members to run commands on this Mac?",
              isPresented: $confirmMembers
            ) {
              Button("Allow Shell Access", role: .destructive) {
                settings.change(.members, to: true, on: ws.local)
              }
              Button("Cancel", role: .cancel) {}
            } message: {
              Text(
                "Anyone on your tailnet who can reach this server will be able to run commands as you and read your files."
              )
            }
          if let error = tail.text("error").nonempty { Text(error).foregroundStyle(.red) }
          if !endpoint.isEmpty {
            LabeledContent("Address", value: endpoint)
            Button("Copy URL") { copy(endpoint) }
          }
          HStack {
            Button("Rename") { send("tailscale.rename", ["hostname": name]) }
            Button("Disable") { send("tailscale.disable") }
            Button("Sign Out") { send("tailscale.logout") }
          }
        }
        if !settings.issue.isEmpty { Text(settings.issue).foregroundStyle(.red) }
      }
      Section("Pair a Saurus device") {
        if case .ready = PairingStep(connected: ws.local.connected, status: status),
          status.text("name") == "saurus"
        {
          PairingControls(host: ws.local, settings: settings, name: name)
            .disabled(settings.changing)
        } else {
          Text("Pairing requires a Saurus server with an active Tailscale HTTPS address.")
            .foregroundStyle(.secondary)
        }
        ForEach(pairing.rows("devices"), id: \.pairID) { device in
          HStack {
            Text(device.text("name"))
            if device["connected"] as? Bool == true {
              Text("Connected").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove") { confirmRemoval = device.text("id") }
          }
        }
      }
    }.confirmationDialog(
      "Remove this device’s pairing?",
      isPresented: Binding(
        get: { !confirmRemoval.isEmpty }, set: { if !$0 { confirmRemoval = "" } })
    ) {
      Button("Remove", role: .destructive) {
        send("pairing.remove", ["device_id": confirmRemoval])
        confirmRemoval = ""
      }
      Button("Cancel", role: .cancel) {}
    }
    .onChange(of: tail.text("dns_name"), initial: true) { _, dns in
      if let first = dns.split(separator: ".").first, name == "saurus" { name = String(first) }
    }
  }
}
extension Dictionary where Key == String, Value == Any {
  fileprivate var pairID: String { text("id") }
}
