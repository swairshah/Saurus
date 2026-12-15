import SwiftUI
import Testing

@testable import Saurus

// Exercise the actual Settings view at minimum width with synthetic entries.
// This test neither starts a bridge nor presents a window.
@Test @MainActor func remoteHostsReferenceLayout() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.local.connected = true
  let a = Host("host:a", "Studio", "ssh://dev@studio")
  a.connected = true
  a.record["icon"] = "macmini"
  let b = Host("host:b", "Continuous Integration", "https://build-farm.example.test")
  b.status = "Disconnected"
  b.record["icon"] = "server.rack"
  let c = Host("host:c", "Research", "ssh://workbench")
  c.status = "Ready to connect"
  c.homeToken = "test-addresses"
  ws.prefs = [:]
  ws.hosts = [ws.local, a, b, c]
  ws.homeList.title = "Studio"
  ws.homeList.endpoint = a.address
  let content = Preferences(ws: ws, section: "Remote Hosts")
    .frame(width: 740, height: 650).environment(\.colorScheme, .dark)
  let view = NSHostingView(rootView: content)
  view.appearance = NSAppearance(named: .darkAqua)
  view.frame = CGRect(x: 0, y: 0, width: 740, height: 650)
  view.layoutSubtreeIfNeeded()
  #expect(view.fittingSize.width == 740 && view.fittingSize.height == 650)
  if let path = ProcessInfo.processInfo.environment["SAURUS_HOST_RENDER"] {
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    let data = try #require(image.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: path))
  }
  if let folder = ProcessInfo.processInfo.environment["SAURUS_SETTINGS_PROOFS"] {
    func proof(_ name: String, _ root: some View, light: Bool = false) throws {
      let panel = NSHostingView(rootView: root.environment(\.colorScheme, light ? .light : .dark))
      panel.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
      panel.frame = CGRect(origin: .zero, size: panel.fittingSize)
      panel.layoutSubtreeIfNeeded()
      let rep = try #require(panel.bitmapImageRepForCachingDisplay(in: panel.bounds))
      panel.cacheDisplay(in: panel.bounds, to: rep)
      let data = try #require(rep.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
    let draft = HostDraft([
      "id": "host:a", "label": a.label, "icon": "macmini",
      "endpoints": ["ssh://dev@studio", "https://studio.example.test"],
      "source": "init.lua:12",
    ])
    try proof("edit-host", HostEditor(ws: ws, draft: draft).background(Color(white: 0.11)))
    ws.homeList = HomeDirectory()
    ws.dark = false
    let single = HostDraft([
      "id": "host:test", "label": "studio-macbook-rex",
      "endpoints": ["https://studio-macbook-rex.example-tailnet.ts.net"],
    ])
    try proof("rex-host", HostEditor(ws: ws, draft: single), light: true)
    try proof("add-host", HostEditor(ws: ws, draft: HostDraft()), light: true)
    ws.dark = true
    ws.prefs["developer.mode.enabled"] = "true"
    ws.local.connected = false
    try proof("developer", Preferences(ws: ws, section: "Developer").frame(width: 740, height: 650))
  }
}
