import AppKit
import Testing

@testable import Saurus

@Test @MainActor func scriptCatalogUsesTheActiveProfile() throws {
  let ws = activityFixture()
  let app = MacAutomation(ws: ws)
  ws.local.config = ["actions": [
    "jump": ["title": "Jump", "category": "Mine", "description": "Visit the next marker."],
    "private": ["title": ""],
    "required": ["title": "Needs a value", "args": ["required": ["path"]]],
  ]]
  let jump = try app.resolve("jump", among: app.actions, kind: "action")
  #expect(jump.name == "Jump" && jump.category == "Mine")
  #expect(jump.summary == "Visit the next marker." && jump.source == .lua)
  let names = Set(app.actions.map(\.uniqueID))
  #expect(names.contains("pane.split.right"))
  #expect(names.isDisjoint(with: ["private", "required", "client.key.forward", "pane.send_key"]))
  ws.local.config = [:]
  #expect(throws: AutomationError.self) { try app.resolve(jump, among: app.actions, kind: "action") }
}

@Test @MainActor func automationAvoidsAmbiguousAndOfflineTargets() async throws {
  let ws = activityFixture()
  let app = MacAutomation(ws: ws)
  let remote = Saurus.Host("other", "Studio", "/tmp/test")
  remote.connected = true
  remote.sessions = [Session(["session_id": "remote", "label": "Work"])]
  ws.hosts.append(remote)
  #expect(app.sessions.map(\.isRemote) == [false, true])
  #expect(throws: AutomationError.self) { try app.resolve("Work", among: app.sessions, kind: "session") }
  let selected = try app.resolve("remote", among: app.sessions, kind: "session")
  #expect(selected.hostName == "Studio")
  remote.connected = false
  #expect(throws: AutomationError.self) { try app.show(selected) }
  #expect(throws: AutomationError.self) {
    try app.resolve(MacAutomation.ID(value: "Work"), among: app.sessions, kind: "session")
  }
  await #expect(throws: AutomationError.self) { _ = try await app.newSession(host: "Studio") }
  #expect(ws.host === ws.local && app.currentSession?.uniqueID == "work")
}

@Test @MainActor func automationFolderScopeAndValidation() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("don't run me")
  try Data().write(to: file)
  let folders = try AppDelegate.containingFolders([file, root, file])
  #expect(folders.map(\.path) == [root.path])
  #expect(try MacAutomation.directory(root, local: true) == root.path)
  #expect(throws: AutomationError.self) { try MacAutomation.directory(file, local: true) }
  #expect(throws: AutomationError.self) { try MacAutomation.directory(root, local: false) }
  #expect(throws: AutomationError.self) { try MacAutomation.directory("~/scripts", local: false) }
  #expect(try MacAutomation.directory("/srv/not-on-this-mac", local: false) == "/srv/not-on-this-mac")
}
