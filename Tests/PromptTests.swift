import AppKit
import Testing

@testable import Saurus

@Test @MainActor func remotePromptsRequireAnActiveActionOnTheSelectedHost() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = ["general.client.remote_control": "false"]
  let remote = Saurus.Host("lab", "Project", "unix:///unused")
  let other = Saurus.Host("other", "Other", "unix:///another")
  remote.connected = true
  other.connected = true
  remote.config = ["actions": ["review": ["title": "Review"]]]
  remote.bridge = Bridge(remote.address)
  remote.sessions = [Session(["session_id": "one"]), Session(["session_id": "two"])]
  remote.active = "one"
  ws.hosts += [remote, other]
  ws.host = remote
  let request: Object = [
    "action": "review", "origin": "key", "call_id": "1",
    "prompt": ["kind": "input", "title": "Review note"],
  ]
  ws.prompt(request, remote)
  #expect(ws.palette == nil)
  ws.performRemoteAction("host:lab:review", origin: "palette")
  let token = try #require(remote.pendingHostActions.keys.first)
  ws.prompt(request, other)
  ws.prompt(request.merging(["action": "unrelated"]) { _, new in new }, remote)
  ws.prompt(["request_id": "1", "kind": "input", "options": ["title": "Old"],
             "action": "review"], remote)
  #expect(ws.palette == nil)
  remote.active = "two"
  ws.prompt(request, remote)
  #expect(ws.palette == nil)
  remote.active = "one"
  ws.prompt(request, remote)
  #expect(ws.palette?.title == "Project · Review note")
  #expect(ws.palette?.hostActionToken == token)
  ws.receive(["type": "response", "id": token, "payload": Object()], remote)
  #expect(ws.palette == nil && remote.pendingHostActions.isEmpty)
  ws.prompt(request, remote)
  #expect(ws.palette == nil)
  ws.performRemoteAction("host:lab:review", origin: "key")
  ws.prompt(request, remote)
  #expect(ws.palette != nil)
  remote.detach("Disconnected")
  #expect(ws.palette == nil && remote.pendingHostActions.isEmpty)
  #expect(!ws.enabled("general.client.remote_control"))
}

@Test func inputPromptKeepsSpacesAndSeparatesHosts() throws {
  var answer: Object = [:]
  let p = try #require(
    Palette.question(
      kind: "input", options: ["title": "Name", "value": "old"],
      requestID: "15", hostID: "a", sender: "Raspberry", reply: { answer = $0 }))
  #expect(p.title == "Raspberry · Name")
  #expect(p.text == "old")
  #expect(p.submitLabel(" a ") == "Use \" a \"")
  p.accept?(" a ")
  #expect(answer.text("text") == " a ")
  p.accept?("")
  #expect(answer["text"] as? String == "")
  p.cancel?()
  #expect(answer["cancelled"] as? Bool == true)
}

@Test func pickerSeparatesCustomTextAndChoiceIDs() throws {
  var answer: Object = [:]
  let items: [Any] = [
    "Basic",
    ["id": "a", "title": "Apple", "icon": "document", "subtitle": "sweet", "detail": "fruit"],
    ["id": "b", "title": "Pear", "icon": "unknown"],
  ]
  func picker(_ opts: Object) -> Palette? {
    let base: Object = ["title": "Pick", "items": items]
    return Palette.question(
      kind: "pick", options: base.merging(opts) { _, new in new }, requestID: "1", hostID: "abc",
      sender: "", reply: { answer = $0 })
  }
  let single = try #require(picker(["allow_other": true]))
  let found = single.visibleChoices("sweet")
  #expect(found.count == 2)
  #expect(found.first?.icon == "doc")
  #expect(single.choices.last?.icon == "")
  found.first?.run()
  #expect(answer["ids"] as? [String] == ["a"])
  found.last?.run()
  #expect(answer.text("text") == "sweet")
  #expect(picker(["items": ["dup", "dup"]]) == nil)
  #expect(picker(["allow_other": true, "multiple": true]) == nil)
  let many = try #require(
    picker(["multiple": true, "items": [["id": "b", "selected": true]] as [Object]]))
  #expect(many.checked == ["b"])
  many.multiple?([])
  #expect(answer["ids"] as? [String] == [])
}
