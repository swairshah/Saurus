import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct PairCode: View {
  let link: String
  private func qr() -> CGImage? {
    let generator = CIFilter.qrCodeGenerator()
    generator.message = Data(link.utf8)
    generator.correctionLevel = "M"
    guard let image = generator.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
    else { return nil }
    return CIContext().createCGImage(image, from: image.extent)
  }
  var body: some View {
    if let image = qr() {
      Image(decorative: image, scale: 1).interpolation(.none).resizable()
        .frame(width: 198, height: 198).padding(16).background(
          .white, in: RoundedRectangle(cornerRadius: 10)
        )
        .accessibilityLabel(
          link.hasPrefix("https://") ? "Server address QR code" : "Saurus pairing code")
    }
  }
}

struct ServerPanel: View {
  @ObservedObject var ws: Workspace
  @ObservedObject var settings: LocalServerSettings
  var status: Object { settings.status }
  @State private var confirmMembers = false
  @State private var name = "saurus"
  @State private var link = ""
  @State private var confirmEnable = false
  @State private var showAddress = false
  @State private var confirmRemoval = ""
  var tail: Object { status.object("tailscale") }
  var pairing: Object { status.object("pairing") }
  var request: Object { pairing.object("request") }
  var endpoint: String { tail.object("https").text("url") }
  var running: Bool { tail.text("state") == "running" }
  func refresh() { settings.refresh(ws.local) }
  func send(_ op: String, _ args: Object = [:]) {
    ws.local.call("server." + op, args) { result in
      if let next = result.text("link").nonempty { link = next }
      refresh()
    }
  }
  func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
  var body: some View {
    Form {
      Section("This Mac") {
        LabeledContent("Server", value: ws.local.connected ? "Running" : "Offline")
        LabeledContent("Sessions", value: "\(ws.local.sessions.count)")
        Button("Copy Server Address") { copy(settings.policy.endpoint) }
          .disabled(!ws.local.connected || settings.policy.endpoint.isEmpty)
        Button("Restart Server…") { ws.restartLocal() }
      }
      ServerVersionSection(version: ws.serverVersion, started: status.text("started_at"))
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
          if !settings.issue.isEmpty { Text(settings.issue).foregroundStyle(.red) }
          if let error = tail.text("error").nonempty { Text(error).foregroundStyle(.red) }
          if !endpoint.isEmpty {
            LabeledContent("Address", value: endpoint)
            HStack {
              Button("Copy URL") { copy(endpoint) }
              Button("Pair via QR Code") { showAddress = true }
                .popover(isPresented: $showAddress) {
                  VStack(spacing: 12) {
                    Text("Pair via QR Code").font(.headline)
                    PairCode(link: endpoint)
                    Text(endpoint).textSelection(.enabled).font(.callout)
                    Text(
                      "Scan from an authorized device on this tailnet. This code shares only the address."
                    )
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                  }.frame(width: 292).padding(20)
                }
            }
          }
          HStack {
            Button("Rename") { send("tailscale.rename", ["hostname": name]) }
            Button("Disable") { send("tailscale.disable") }
            Button("Sign Out") { send("tailscale.logout") }
          }
        }
      }
      Section("Pair a Saurus device") {
        if endpoint.isEmpty {
          Text("Pairing requires an active Tailscale HTTPS address.").foregroundStyle(.secondary)
        } else if pairing.text("open_until").isEmpty {
          Button("Create Pairing Code") { send("pairing.open", ["name": name]) }
        } else {
          if !link.isEmpty {
            HStack {
              Spacer()
              PairCode(link: link)
              Spacer()
            }
            HStack {
              Button("Copy Pairing Link") { copy(link) }
              Button("Cancel Pairing") { send("pairing.close") }
            }
            Text(
              "The link expires in five minutes. On another Mac or Linux computer on your tailnet, pass it to saurus pair - on standard input."
            ).font(.caption).foregroundStyle(.secondary)
          } else {
            Button("Cancel Pairing") { send("pairing.close") }
          }
          if let id = request.text("device_id").nonempty {
            Text(request.text("name") + " wants shell access. Confirm only if the codes match.")
            Text(request.text("code")).font(.title.monospacedDigit().bold()).tracking(4)
            HStack {
              Button("Codes Match – Pair") { send("pairing.confirm", ["device_id": id]) }
              Button("Reject") { send("pairing.reject", ["device_id": id]) }
            }
          }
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
    }.formStyle(.grouped)
      .confirmationDialog(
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
      .onChange(of: pairing.text("open_until")) { _, value in
        if value.isEmpty { link = "" }
      }
      .onChange(of: tail.text("dns_name"), initial: true) { _, dns in
        if let first = dns.split(separator: ".").first, name == "saurus" { name = String(first) }
      }
      .task { await settings.watch(ws.local) }
  }
}
extension Dictionary where Key == String, Value == Any {
  fileprivate var pairID: String { text("id") }
}
