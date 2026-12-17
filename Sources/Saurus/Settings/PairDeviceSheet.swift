import SwiftUI

struct PairDeviceSheet: View {
  @ObservedObject var ws: Workspace
  @ObservedObject var settings: LocalServerSettings
  @Environment(\.dismiss) private var dismiss
  @State private var confirmEnable = false
  var step: PairingStep { PairingStep(connected: ws.local.connected, status: settings.status) }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(systemName: "qrcode.viewfinder").font(.system(size: 30, weight: .medium))
          .foregroundStyle(ws.themeAccent)
        VStack(alignment: .leading, spacing: 3) {
          Text("Pair Device").font(.title2.bold())
          Text("Saurus Server on this Mac").foregroundStyle(ws.ink.opacity(0.77))
        }
        Spacer()
      }.padding(20)
      Divider()
      VStack(spacing: 11) {
        content
        if !settings.issue.isEmpty { Text(settings.issue).foregroundStyle(.red) }
      }
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .disabled(settings.changing)
      .padding(18).frame(maxWidth: .infinity, minHeight: 190)
      Divider()
      HStack {
        Button("Server Settings…") {
          dismiss()
          DispatchQueue.main.async { SettingsPanel.show(ws, section: "Server") }
        }
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(
          HostButton(color: ws.themeAccent, primary: true))
      }.padding(16)
    }
    .frame(width: 420).background(ws.settingsBackground).foregroundStyle(ws.ink)
    .buttonStyle(HostButton(color: ws.themeAccent))
    .tint(ws.themeAccent)
    .task { await settings.watch(ws.local) }
    .confirmationDialog(
      "Allow shell access from your Tailscale devices?", isPresented: $confirmEnable
    ) {
      Button("Enable Tailscale") {
        if step == .disabled {
          settings.send(
            "tailscale.enable", ["hostname": "saurus", "allow_tailnet_members": false], on: ws.local
          )
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Your own devices on this tailnet will be able to run commands and read files as you.")
    }
  }

  @ViewBuilder private var content: some View {
    switch step {
    case .offline:
      title("Server offline", "Reconnect to the local server to pair a device.")
      Button("Reconnect") { ws.reconnectHost(ws.local) }.disabled(ws.local.bridge != nil)
    case .checking, .starting:
      ProgressView().controlSize(.small)
      Text(step == .checking ? "Checking server status…" : "Starting Tailscale…")
      retry
    case .disabled:
      title(
        "Connect through Tailscale",
        "Turn on the built-in Tailscale connection to give this Mac a private HTTPS address.")
      Button("Enable Tailscale…") { confirmEnable = true }
    case .signIn(let url):
      title(
        "Sign in to Tailscale",
        "Use the same tailnet on both devices. The QR code will appear here when HTTPS is ready.")
      if let url {
        Link("Sign In to Tailscale", destination: url)
      } else {
        Button("Request Sign-In Link") { settings.send("tailscale.login", on: ws.local) }
      }
    case .approval:
      title(
        "Waiting for device approval",
        "Ask a tailnet administrator to approve this Mac. This sheet updates automatically.")
      Link(
        "Open Tailscale Devices",
        destination: URL(string: "https://console.tailscale.com/admin/machines")!)
      retry
    case .https:
      title(
        "Waiting for HTTPS",
        "Check that MagicDNS and HTTPS certificates are enabled for your tailnet. Saurus will show the code once the server starts serving HTTPS."
      )
      Link(
        "Open Tailscale DNS Settings",
        destination: URL(string: "https://console.tailscale.com/admin/dns")!)
      retry
    case .problem(let message):
      title("Tailscale needs attention", message)
      retry
    case .ready(let address):
      let pairing = settings.status.object("pairing")
      if pairing.text("open_until").isEmpty {
        PairCode(link: address)
        Text(address).font(.callout.weight(.medium)).textSelection(.enabled)
        Text(
          "Scan with a device that already has access to this server. This code shares only its address."
        )
        .foregroundStyle(ws.ink.opacity(0.77))
        Button("Copy Address") { copyPairingText(address) }
      }
      if settings.status.text("name") == "saurus" {
        if pairing.text("open_until").isEmpty { Divider() }
        PairingControls(host: ws.local, settings: settings, caption: ws.ink.opacity(0.77))
      }
    }
  }

  private func title(_ title: String, _ detail: String) -> some View {
    VStack(spacing: 8) {
      Text(title).font(.headline)
      Text(detail).foregroundStyle(ws.ink.opacity(0.77)).lineSpacing(2)
    }
  }
  private var retry: some View { Button("Retry") { settings.refresh(ws.local) } }
}

@MainActor private func copyPairingText(_ value: String) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(value, forType: .string)
}

struct PairingControls: View {
  let host: Host
  @ObservedObject var settings: LocalServerSettings
  var name: String = ""
  var caption: Color = .secondary
  var body: some View {
    let pairing = settings.status.object("pairing")
    let request = pairing.object("request")
    if let id = request.text("device_id").nonempty {
      Text(request.text("name") + " wants shell access. Confirm only if the codes match.")
      Text(request.text("code")).font(.title.monospacedDigit().bold()).tracking(4)
      HStack {
        Button("Codes Match – Pair") {
          settings.send("pairing.confirm", ["device_id": id], on: host)
        }
        .disabled(request.text("code").isEmpty)
        Button("Reject") { settings.send("pairing.reject", ["device_id": id], on: host) }
      }
    } else if pairing.text("open_until").isEmpty {
      Button("Create Pairing Code") {
        settings.send("pairing.open", name.isEmpty ? [:] : ["name": name], on: host)
      }
      Text(
        "For a new Saurus device on this tailnet. You’ll confirm a matching code before granting shell access."
      )
      .font(.caption).foregroundStyle(caption)
    } else {
      if let link = settings.pairingLink {
        PairCode(link: link).frame(maxWidth: .infinity)
        Text(
          "On the other Mac or Linux computer, run saurus pair - and paste the link. It expires in five minutes."
        )
        .font(.callout).foregroundStyle(caption)
      } else {
        Text(
          "A pairing code is already open. Use the original link or cancel it before creating another."
        )
        .foregroundStyle(caption)
      }
    }
    if !pairing.text("open_until").isEmpty {
      HStack {
        if request.isEmpty && settings.pairingLink != nil {
          Button("Copy Pairing Link") {
            if let current = settings.pairingLink { copyPairingText(current) }
          }
        }
        Button("Cancel Pairing") { settings.send("pairing.close", on: host) }
      }
    }
  }
}
