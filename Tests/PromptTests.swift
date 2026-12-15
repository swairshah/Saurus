import Testing

@testable import Saurus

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
