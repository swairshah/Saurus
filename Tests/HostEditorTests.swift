import AppKit
import Testing

@testable import Saurus

@Test func hostDraftPreservesUnknownKeysAndOrder() {
  var draft = HostDraft([
    "id": "host:abc", "label": "Studio", "icon": "macmini",
    "source": "init.lua:2", "updated_at": "yesterday", "added_from": "laptop",
    "endpoints": ["unix:///tmp/first", "ssh://build"],
    "extra": ["keep": "yes"],
  ])
  #expect(draft.editing && draft.valid)
  draft.label = "  Lab  "
  draft.addresses.swapAt(0, 1)
  draft.icon = ""
  let payload = draft.record
  #expect(payload.text("label") == "Lab")
  #expect(payload.text("added_from") == "laptop")
  #expect(payload.object("extra").text("keep") == "yes")
  #expect(payload.text("id") == "host:abc")
  #expect(payload["source"] == nil && payload["updated_at"] == nil && payload["icon"] == nil)
  #expect(payload["endpoints"] as? [String] == ["ssh://build", "unix:///tmp/first"])
  draft.addresses.append(.init(value: "  "))
  #expect(!draft.valid)
  #expect(!HostDraft().valid)
}

@Test @MainActor func connectionSurvivesHostEdits() {
  let ws = Workspace()
  let addresses = ["unix:///tmp/first", "unix:///tmp/second", "ssh://build"]
  let peer = Host("host:abc", "Studio", addresses[0])
  peer.record = ["endpoints": addresses]
  peer.connected = true
  ws.hosts = [ws.local, peer]
  ws.host = peer
  peer.nextEndpoint()
  #expect(peer.address == addresses[1])
  let updated: Object = [
    "host_id": peer.id, "address": addresses[0], "label": "Renamed", "endpoints": addresses,
    "record": ["endpoints": addresses, "icon": "server.rack"],
  ]
  ws.reconcileHosts([updated])
  #expect(ws.host === peer && ws.hosts.last === peer)
  #expect(peer.address == addresses[1] && peer.connected && peer.label == "Renamed")
  peer.nextEndpoint()
  #expect(peer.address == addresses[2])
  peer.nextEndpoint()
  #expect(peer.address == addresses[0])
}

