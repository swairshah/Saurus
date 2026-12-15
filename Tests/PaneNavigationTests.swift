import Testing

@testable import Saurus

@Test func navigationTracksHostsAndSkipsClosedPanes() {
  let a = PaneAddress(host: "local", block: "first")
  let b = PaneAddress(host: "local", block: "second")
  let c = PaneAddress(host: "remote", block: "first")
  let d = PaneAddress(host: "remote", block: "second")
  var trail = PaneNavigation()
  let live: Set<PaneAddress> = [a, c, d]
  #expect(trail.step(forward: false, live: live) == nil)
  for pane in [a, b, c, c, d] { trail.visit(pane) }
  #expect(trail.step(forward: false, live: live) == c)
  trail.visit(c)
  #expect(trail.step(forward: false, live: live) == a)
  #expect(trail.step(forward: false, live: live) == nil)
  #expect(trail.step(forward: true, live: live) == c)
  #expect(trail.step(forward: true, live: live) == d)
  #expect(trail.step(forward: true, live: live) == nil)
  #expect(trail.step(forward: false, live: live) == c)
  trail.visit(a)
  #expect(trail.step(forward: true, live: live) == nil)
  #expect(trail.step(forward: false, live: live) == c)
}

@Test func navigationLimitsVisits() {
  var trail = PaneNavigation()
  let entries = (0...210).map { PaneAddress(host: "local", block: String($0)) }
  let live = Set(entries)
  for pane in entries { trail.visit(pane) }
  for pane in entries.suffix(200).dropLast().reversed() {
    #expect(trail.step(forward: false, live: live) == pane)
  }
  #expect(trail.step(forward: false, live: live) == nil)
}
