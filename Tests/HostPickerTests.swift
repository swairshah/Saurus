import AppKit
import Testing

@testable import Saurus

@Test @MainActor func hostCommandsResolveOnlyEligibleTargets() throws {
  let ws = activityFixture()
  for action in [
    "client.host.switch", "client.host.connect", "client.host.disconnect", "client.host.remove",
    "session.new.on_host", "client.host.forward_port",
  ] {
    #expect(!ws.commandAvailable(action))
  }
  let online = Host("studio-id", "Studio", "unix:///tmp/studio-test")
  let offline = Host("desk-id", "Desk", "unix:///tmp/desk-test")
  online.connected = true
  ws.hosts += [online, offline]
  #expect(HostCommand.connect.candidates(in: ws).map(\.id) == [offline.id])
  #expect(HostCommand.disconnect.candidates(in: ws).map(\.id) == [online.id])
  #expect(HostCommand.remove.candidates(in: ws).map(\.id) == [online.id, offline.id])
  #expect(HostCommand.newSession.candidates(in: ws).map(\.id) == [ws.local.id, online.id])
  #expect(ws.commandAvailable("client.host.connect", args: ["host": " Desk "]))
  #expect(ws.commandAvailable("client.host.disconnect", args: ["host": online.id]))
  #expect(!ws.commandAvailable("client.host.connect", args: ["host": online.id]))
  for label in ["", " ", "unknown", ws.local.id, "Desk"] {
    #expect(!ws.commandAvailable("client.host.disconnect", args: ["host": label]))
    ws.perform("client.host.disconnect", ["host": label])
    #expect(ws.palette == nil && online.connected)
  }
  offline.label = online.label
  #expect(!ws.commandAvailable("client.host.disconnect", args: ["host": "Studio"]))
  #expect(ws.commandAvailable("client.host.disconnect", args: ["host": online.id]))
}

@Test @MainActor func hostPickerFiltersRestoresAndRevalidates() throws {
  let ws = activityFixture()
  let studio = Host("studio", "Studio", "unix:///tmp/studio-test")
  studio.sessions = [pickerSession("project")]
  studio.active = "project"
  studio.connected = true
  ws.hosts.append(studio)
  ws.hostFilter = .only([ws.local.id])
  ws.collapsed = [studio.id, "project"]
  let query = "switch host"
  ws.openCommands()
  let model = try #require(ws.palette)
  let switchHost = try #require(CommandResults(ws, model: model, query: query).rows.first {
    $0.id == .command("client.host.switch")
  })
  ws.dismiss(cancel: false)
  switchHost.open(in: ws, query: query)
  let picker = try #require(ws.palette)
  #expect(picker.isCommandList && picker.hostPicker?.prefix == "Switch Host")
  func rows(_ query: String) -> [CommandResults.Row] {
    CommandResults(ws, model: picker, query: query).rows
  }
  #expect(rows("").filter(\.current).map(\.title) == [ws.local.label])
  #expect(rows("missing").isEmpty)
  #expect(rows("std").map(\.title) == ["Studio"])
  let stale = try #require(rows("studio").first)
  let escape = try activityKey("\u{1b}", 53)
  ws.palette?.text = "studio"
  #expect(ws.handle(escape) && ws.palette?.id == picker.id && ws.palette?.text == "")
  #expect(ws.handle(escape) && ws.palette?.commandSelection == switchHost.id && ws.palette?.text == query)
  ws.dismiss()
  studio.connected = false
  #expect(rows("").isEmpty)
  stale.open(in: ws)
  #expect(ws.host === ws.local)
  studio.connected = true
  studio.connectionGeneration += 1
  stale.open(in: ws)
  #expect(ws.host === ws.local)
  let live = try #require(rows("studio").first)
  ws.hosts[1] = Host(studio.id, studio.label, studio.address)
  ws.hosts[1].connected = true
  live.open(in: ws)
  #expect(ws.host === ws.local)
  ws.hosts[1] = studio
  live.open(in: ws)
  #expect(ws.host === studio && ws.tab?.id == "project-0")
  #expect(ws.collapsed.isEmpty && ws.sidebarHosts.contains { $0 === studio })
  #expect(ws.commandAvailable("client.host.forward_port"))
}
