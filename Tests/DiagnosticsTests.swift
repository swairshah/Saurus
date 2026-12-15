import SwiftUI
import Testing

@testable import Saurus

@Test func diagnosticPayloadDistinguishesMissingAndEmpty() throws {
  #expect(try DiagnosticsModel.parse(" \n") == nil)
  #expect(try DiagnosticsModel.parse("{}")?.count == 0)
  #expect(try DiagnosticsModel.parse("{\"x\":3}")?["x"] as? Int == 3)
  #expect(throws: Error.self) { try DiagnosticsModel.parse("[1,2]") }
  #expect(throws: Error.self) { try DiagnosticsModel.parse("a") }
}

@Test func diagnosticLogClearAndTruncate() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  try Data("one\n".utf8).write(to: url)
  var log = DiagnosticLog()
  try log.read(url)
  #expect(log.contents == "one\n")
  log.contents = ""
  try log.read(url)
  #expect(log.contents.isEmpty)
  try Data("one\ntwo\n".utf8).write(to: url)
  try log.read(url)
  #expect(log.contents == "two\n")
  try Data("three\n".utf8).write(to: url)
  try log.read(url)
  #expect(log.contents == "three\n")
  try Data(repeating: 65, count: 200000).write(to: url)
  try log.read(url)
  #expect(log.contents.count == DiagnosticLog.limit)
}

@Test func trafficRecorderDoesNotStorePayloads() {
  let r = TrafficRecorder()
  let id = UUID()
  r.connect(id)
  r.outgoing(id, "test", id: "1", bytes: 35)
  #expect(r.snapshot().events.isEmpty)
  r.setRecording(true)
  r.outgoing(id, "server.version", id: "2", bytes: 35)
  r.incoming(
    id, ["id": "2", "type": "response", "payload": ["text": "private"]], bytes: 80, first: true)
  r.incoming(id, ["type": "output", "data": "private"], bytes: 20, first: false)
  let shot = r.snapshot()
  #expect(shot.connections == 1)
  #expect(shot.events.map(\.kind) == [.request, .handshake, .reply, .bytes])
  #expect(shot.events[2].duration != nil)
  #expect(!shot.events.contains(where: { $0.name.contains("private") }))
  r.setRecording(false)
  r.close(id, failed: true)
  #expect(r.snapshot().events.count == 4)
  r.clear()
  #expect(r.snapshot().events.isEmpty)
  #expect(r.snapshot().connections == 0)
}

@Test func graphicsMeasurements() {
  var stat = Utilization()
  #expect(stat.mean == nil)
  stat.record(0)
  stat.record(15)
  stat.record(45)
  stat.record(150)
  #expect(stat.count == 3)
  #expect(stat.mean == 20)
  #expect(stat.value == nil)
  #expect(stat.maximum == 45)
}
@Test @MainActor func plainTextMenuIntegration() {
  let edit = NSMenu()
  edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
  edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
  installPlainTextPaste(in: edit)
  installPlainTextPaste(in: edit)
  #expect(edit.items.map(\.title) == ["Paste", "Paste and Match Style", "Delete"])
  #expect(edit.items[1].action == #selector(NSTextView.pasteAsPlainText(_:)))
  #expect(edit.items[1].keyEquivalentModifierMask == [.command, .shift, .option])
}

@Test func menuShortcutOverrides() {
  var model = MenuSnapshot()
  #expect(model.shortcut("client.find.previous") == nil)
  #expect(model.shortcut("pane.go_to_directory") != nil)
  model.searching = true
  #expect(model.shortcut("client.find.previous") != nil)
  #expect(model.shortcut("pane.go_to_directory") == nil)
  model.keys["client.tab.new"] = "ctrl+cmd+l"
  #expect(model.shortcut("client.tab.new")?.modifiers == [.control, .command])
  #expect(model.shortcut("client.tab.new")?.key == "l")
  #expect(MenuSnapshot.parse("cmd+/")?.key == "/")
  #expect(MenuSnapshot.parse("mode/cmd+/") == nil)
  #expect(MenuSnapshot.parse("ctrl+b>c") == nil)
  #expect(MenuSnapshot.parse("shift+cmd+left")?.key == .leftArrow)
  #expect(MenuSnapshot.parse("shift+cmd+enter")?.key == .return)
}
