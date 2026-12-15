import Testing

@testable import Saurus

@Test func remotePathEntries() {
  let data: Object = [
    "path": "/srv/project", "status": "ok",
    "entries": [
      ["name": "dev run", "file": true],
      ["name": "folder", "symlink": true],
      ["name": "O'Brien", "file": true],
      ["name": "bad\rcommand", "file": true],
      ["name": "../unsafe", "file": true],
      ["name": ".dotfile", "file": true],
    ] as [Object],
  ]
  let paths = BrowserPath.entries(data, includeHidden: false)
  #expect(paths.first == BrowserPath(path: "/srv/project/folder", directory: true))
  #expect(paths.count == 3)
  #expect(BrowserPath.entries(data, includeHidden: true).count == 4)
  #expect(BrowserPath.quoted("/srv/project/dev run") == "'/srv/project/dev run'")
  #expect(BrowserPath.quoted("/srv/O'Brien") == "'/srv/O'\\''Brien'")
  #expect(BrowserPath.quoted("/srv/input\u{1B}") == nil)
}
@Test func pathQuerySuppliesParentAndPrefix() {
  #expect(BrowserPath.query("/tmp/build").0 == "/tmp")
  #expect(BrowserPath.query("/tmp/build").1 == "build")
  #expect(BrowserPath.query("/tmp/build/").0 == "/tmp/build")
  #expect(BrowserPath.query("~").0 == "~")
  #expect(BrowserPath.query("~/file").0 == "~")
  #expect(BrowserPath.query("src").0 == "")
  #expect(BrowserPath.query("/src").0 == "/")
}

@MainActor @Test func registersOnlyKnownGlobalKeys() {
  #expect(GlobalShortcuts.keyCode("ctrl+cmd+l")?.0 == 37)
  #expect(GlobalShortcuts.keyCode("ctrl+cmd+l")?.1 != 0)
  #expect(GlobalShortcuts.keyCode("l") == nil)
  #expect(GlobalShortcuts.keyCode("cmd+unknown") == nil)
}
