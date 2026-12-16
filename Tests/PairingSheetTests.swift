import AppKit
import CoreImage
import SwiftUI
import Testing

@testable import Saurus

private let address = "https://macbook.example.ts.net"
private func status(
  _ state: String, https: String = "available", url: String = address, auth: String = "",
  error: String = ""
) -> Object {
  let tail: Object = [
    "state": state, "https": ["state": https, "url": url], "auth_url": auth, "error": error,
  ]
  return [
    "name": "saurus", "tailscale": tail, "instance_id": "fixture", "pairing": ["state": "off"],
  ]
}

@Test func pairingSheetSteps() {
  func step(_ value: Object) -> PairingStep { PairingStep(connected: true, status: value) }
  #expect(PairingStep(connected: false, status: status("running")) == .offline)
  #expect(step([:]) == .checking)
  #expect(step(status("disabled")) == .disabled)
  #expect(step(status("starting")) == .starting)
  #expect(step(status("needs_login", auth: "file:///tmp/example")) == .signIn(nil))
  let login = "https://login.example.org/sign-in"
  #expect(step(status("needs_login", auth: login)) == .signIn(URL(string: login)))
  #expect(step(status("needs_machine_approval")) == .approval)
  #expect(step(status("running", https: "pending")) == .https)
  #expect(step(status("running", error: "Server failed")) == .problem("Server failed"))
  for url in [
    "http://example.org", "https://name@example.org", address + "/other", address + "?a=v",
    address + "#test",
  ] {
    #expect(step(status("running", url: url)) == .https)
  }
  #expect(step(status("running")) == .ready(address))
}

@Test func pairingSheetInviteLifetime() throws {
  let expiry = "2031-12-10T05:55:19.072945176Z"
  let link = "saurus://pair?a=https%3A%2F%2Fmacbook.example.ts.net&n=Example&t=fixture"
  let result: Object = ["link": link, "pairing": ["open_until": expiry]]
  let invitation = try #require(PairingInvitation(result: result, instance: "fixture"))
  let before = invitation.expiry.addingTimeInterval(-60)
  var current = status("running")
  current["pairing"] = result["pairing"]
  #expect(invitation.isCurrent(current, now: before))
  #expect(!invitation.isCurrent(current, now: invitation.expiry))
  var moved = current
  moved["tailscale"] = status("running", url: "https://other.example.ts.net")["tailscale"]
  #expect(!invitation.isCurrent(moved, now: before))
  moved = current
  moved["instance_id"] = "other"
  #expect(!invitation.isCurrent(moved, now: before))
  current["pairing"] = ["open_until": "2031-12-10T05:56:20Z"]
  #expect(!invitation.isCurrent(current, now: before))
  current["pairing"] = ["state": "off"]
  #expect(!invitation.isCurrent(current, now: before))
  #expect(PairingInvitation(result: [:], instance: "fixture") == nil)
}

@Test @MainActor func pairingSheetAction() {
  _ = NSApplication.shared
  let ws = Workspace()
  let menu = NSMenu()
  AppPresence.shared.populate(menu, version: ws.serverVersion)
  #expect(
    menu.item(withTitle: "Pair Device with QR Code…")?.action == #selector(AppPresence.pairDevice))
  ws.perform("client.pair_device")
  #expect(ws.showingPairDevice)
  #expect(!ws.serverSettings.changing && ws.serverSettings.pairingLink == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_SERVER_PROOFS"] != nil))
@MainActor func pairingSheetRender() async throws {
  _ = NSApplication.shared
  let folder = try #require(ProcessInfo.processInfo.environment["SAURUS_SERVER_PROOFS"])
  let ws = Workspace()
  ws.local.connected = true
  let detector = try #require(
    CIDetector(
      ofType: CIDetectorTypeQRCode, context: nil,
      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
  for dark in [false, true] {
    ws.dark = dark
    for state in ["running", "disabled"] {
      let sheet = PairDeviceSheet(ws: ws, settings: LocalServerSettings(status: status(state)))
      let view = NSHostingView(rootView: sheet.environment(\.colorScheme, dark ? .dark : .light))
      view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      view.frame = CGRect(origin: .zero, size: view.fittingSize)
      let window = NSWindow(
        contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
      window.appearance = view.appearance
      window.contentView = view
      window.alphaValue = 0
      window.isExcludedFromWindowsMenu = true
      window.orderBack(nil)
      defer { window.orderOut(nil) }
      view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(180))
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      let path = URL(fileURLWithPath: folder).appendingPathComponent(
        "pairing-" + state + (dark ? "-dark" : "") + ".png")
      try rep.representation(using: .png, properties: [:])?.write(to: path)
      let code = try #require(rep.cgImage)
      let values = detector.features(in: CIImage(cgImage: code)).compactMap {
        ($0 as? CIQRCodeFeature)?.messageString
      }
      #expect(values == (state == "running" ? [address] : []))
      #expect(view.frame.height < 700)
    }
  }
}
