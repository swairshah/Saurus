import AppKit
import Testing

@testable import Saurus

private func leaf(_ id: String) -> Object { ["block_id": id] }
private func joint(
  _ id: String, _ a: Object, _ b: Object, _ ratio: Double = 0.5, vertical: Bool = false
) -> Object {
  [
    "split_id": id, "direction": vertical ? "vertical" : "horizontal",
    "before": a, "after": b, "ratio": ratio,
  ]
}

@Test func splitBalanceCountsAdjacentPanesOnEachAxis() throws {
  let a = leaf("a"), b = leaf("b"), c = leaf("c"), d = leaf("d")
  let fourth = joint("root", a, joint("two", b, joint("three", c, d)))
  let plan = SplitBalance(fourth).changes()
  #expect(plan.moves.map(\.even) == [1.0 / 3, 0.25])
  #expect(plan.moves.map(\.block) == ["b", "a"])
  #expect(!plan.overridesRatio)
  let inside = joint("last", c, d, vertical: true)
  let mixed = joint("root", a, joint("two", b, inside, 0.7, vertical: true))
  let only = try #require(SplitBalance(mixed).changes().moves.first)
  #expect(only.id == "two" && only.even == 1.0 / 3)
  let left = joint("root", joint("two", b, a), inside)
  #expect(SplitBalance(left).changes().moves.map(\.even) == [2.0 / 3])
  #expect(SplitBalance([:]).changes().moves.isEmpty)
}

@Test func splitBalanceKeepsManualDividersAndReleasesThemOnExplicitBalance() {
  let a = leaf("a"), b = leaf("b"), c = leaf("c")
  let before = SplitBalance(joint("one", a, b, 0.64))
  let after = SplitBalance(joint("one", a, joint("two", b, c, 0.8), 0.64))
  let plan = after.changes(since: before)
  #expect(plan.moves.map(\.id) == ["two"])
  #expect(plan.overridesRatio)
  #expect(after.changes().moves.map(\.even) == [0.5, 1.0 / 3])
  let normal = SplitBalance(joint("one", a, joint("two", b, c), 1.0 / 3))
  let closed = SplitBalance(joint("one", a, b, 1.0 / 3))
  #expect(closed.changes(since: normal).moves.map(\.even) == [0.5])
  #expect(!closed.changes(since: normal).overridesRatio)
  for (n, count) in [(0.495, 1), (0.49, 0), (0.64, 0)] {
    let old = SplitBalance(joint("one", a, b, n))
    let new = SplitBalance(joint("one", a, joint("two", b, c), n))
    #expect(new.changes(since: old).moves.count == count)
  }
}

@Test func splitBalancePipelinesBurstAndCloseBeforeResizeReply() {
  let a = leaf("a"), b = leaf("b"), c = leaf("c"), d = leaf("d")
  let first = SplitBalance(joint("one", a, b))
  let next = SplitBalance(joint("one", a, joint("two", b, c)))
  let last = SplitBalance(joint("one", a, joint("two", b, joint("three", c, d))))
  let pending = ["one": 1.0 / 3]
  #expect(next.changes(since: first, pending: pending).moves.isEmpty)
  #expect(last.changes(since: next, pending: pending).moves.map(\.even) == [1.0 / 3, 0.25])
  #expect(first.changes(since: next, pending: pending).moves.map(\.even) == [0.5])
}

@Test @MainActor func splitBalanceNoticesOnlyForChangedRatiosInCurrentSession() {
  let ws = activityFixture()
  let h = ws.local
  func tab(_ id: String, _ layout: Object) -> Tab {
    let blocks = LayoutPart.collect(layout).filter { !$0.split }.map { ["block_id": $0.id] }
    let layer: Object = ["layer_id": id, "layout": layout, "blocks": blocks]
    return Tab(["window_id": id, "layers": [layer]])
  }
  let old = tab("tools", leaf("b"))
  let new = tab("tools", joint("id", leaf("b"), leaf("c"), 0.7))
  h.sessions[0].tabs[1] = new
  h.sessions[0].active = "main"
  let prior = [old.id: old]
  ws.autobalance(h, priorTabs: [:])
  #expect(ws.notice.isEmpty)
  ws.prefs["interface.splits_focus.autobalance"] = "false"
  ws.autobalance(h, priorTabs: prior)
  #expect(ws.notice.isEmpty)
  ws.prefs.removeValue(forKey: "interface.splits_focus.autobalance")
  #expect(ws.enabled("interface.splits_focus.autobalance"))
  h.connected = false
  ws.autobalance(h, priorTabs: prior)
  #expect(ws.notice.isEmpty)
  h.connected = true
  ws.autobalance(h, priorTabs: prior)
  #expect(ws.notice.contains("Autobalance splits"))
  ws.notice = ""
  ws.autobalance(h, priorTabs: [new.id: new])
  #expect(ws.notice.isEmpty)
}

@Test func splitBalanceDragSnapsOnceAndUsesTheOriginalPosition() throws {
  var drag = DividerDrag()
  #expect(drag.update(ratio: 0.25, translation: 30, extent: 0) == nil)
  let firstUpdate = drag.update(ratio: 0.25, translation: 96, extent: 400)
  let first = try #require(firstUpdate)
  #expect(first.ratio == 0.5 && first.alignment)
  // A server snapshot can arrive in the middle of a drag.
  #expect(drag.update(ratio: 0.5, translation: 107, extent: 400) == nil)
  let awayUpdate = drag.update(ratio: 0.5, translation: 120, extent: 400)
  let away = try #require(awayUpdate)
  #expect(away.ratio == 0.55 && !away.alignment)
  #expect(drag.update(ratio: 0.55, translation: 101, extent: 400)?.alignment == true)
  #expect(drag.update(ratio: 0.5, translation: -400, extent: 400)?.ratio == 0.08)
  #expect(drag.update(ratio: 0.5, translation: 600, extent: 400)?.ratio == 0.92)
  var centered = DividerDrag()
  #expect(centered.update(ratio: 0.5, translation: 4, extent: 1000) == nil)
  #expect(centered.update(ratio: 0.5, translation: 10, extent: 1000)?.alignment == false)
}

@Test @MainActor func compactPanesShareTheDividerWithoutLosingColumns() throws {
  let ws = Workspace()
  ws.prefs = ["interface.panes.density": "compact"]
  // A 1103 pt window has an extra point under the outer stroke on each side.
  let size = CGSize(width: 1105, height: 672)
  let layout = joint("divider", leaf("a"), leaf("b"))
  let parts = LayoutPart.collect(layout, size: size, gap: ws.paneGap)
  let left = try #require(parts.first { $0.id == "a" })
  let right = try #require(parts.first { $0.id == "b" })
  #expect(left.rect.maxX == right.rect.minX)
  #expect(left.rect.width == 552.5 && right.rect.width == 552.5)
  let inset = CGFloat(ws.panePadding.horizontal)
  #expect(Int((left.rect.width - 2 * inset) / 7) == 76)
  let divider = try #require(LayoutPart.divider(in: parts, block: "a", toward: "right", fallback: false))
  #expect(divider.center == left.rect.maxX)
  ws.prefs["interface.panes.density"] = "comfortable"
  #expect(ws.paneGap == 8)
}

@Test func splitResizePicksTheRequestedEdgeAndProtectsNestedPanes() throws {
  let layout = joint("outer", leaf("a"), joint("inner", leaf("b"), leaf("c")))
  let parts = LayoutPart.collect(layout, size: CGSize(width: 1312, height: 866), gap: 8)
  let left = try #require(LayoutPart.divider(in: parts, block: "b", toward: "left", fallback: true))
  let right = try #require(LayoutPart.divider(in: parts, block: "b", toward: "right", fallback: true))
  #expect(left.id == "outer" && right.id == "inner")
  #expect(left.center == 656 && right.center == 986)
  #expect(left.resized(by: -0.03) == 0.47)
  #expect(abs(left.resized(by: 1) - (1 - 338.0 / 1304)) < 0.000001)
  #expect(abs(right.resized(by: -1) - 165.0 / 644) < 0.000001)
  #expect(LayoutPart.divider(in: parts, block: "c", toward: "right", fallback: true)?.id == "inner")
  #expect(LayoutPart.divider(in: parts, block: "c", toward: "right", fallback: false) == nil)
  #expect(LayoutPart.divider(in: parts, block: "a", toward: "up", fallback: true) == nil)
  let after = LayoutPart.collect(layout, size: CGSize(width: 1312, height: 866), gap: 8,
                                 pending: ["outer": 0.47, "inner": 0.54])
  let updated = try #require(after.first { $0.id == "inner" })
  #expect(abs(updated.resized(by: 1) - 0.758461178124) < 0.000001)
  #expect(abs(updated.resized(by: 0.05) - 0.59) < 0.000001)
}

@Test func splitResizeLimitsApplyAlongTheDividerAxis() throws {
  let layout = joint("row", leaf("a"), joint("column", leaf("b"), leaf("c")), vertical: true)
  let parts = LayoutPart.collect(layout, size: CGSize(width: 1312, height: 866), gap: 8)
  let row = try #require(LayoutPart.divider(in: parts, block: "b", toward: "up", fallback: true))
  #expect(row.id == "row")
  #expect(abs(row.resized(by: 1) - (1 - 120.0 / 858)) < 0.000001)
  let tiny = LayoutPart.collect(layout, size: CGSize(width: 180, height: 100), gap: 8)
  #expect(tiny.allSatisfy { !$0.split || $0.resized(by: 0.5) == $0.ratio })
  #expect(LayoutPart.collect([:]).isEmpty)
}

@MainActor private func dividerSession(_ revision: Int, ratio: Double = 0.5) -> Session {
  let tree = joint("divider", leaf("one"), leaf("two"), ratio)
  let layer: Object = ["layer_id": "base", "layout": tree, "blocks": [leaf("one"), leaf("two")]]
  let tab: Object = ["window_id": "work", "focused_block_id": "one", "layers": [layer]]
  return Session(["session_id": "session", "windows": [tab], "revision": revision])
}

@Test @MainActor func dividerFollowsLatestMoveThroughConcurrentSnapshots() throws {
  let h = Saurus.Host("lab", "Lab", "")
  h.connected = true
  h.sessions = [dividerSession(4)]
  let moves = h.dividerMoves
  let token = try #require(moves.propose("divider", block: "one", ratio: 0.6))
  // A second gesture reverses direction before the first reply.
  for value in [0.65, 0.57, 0.45, 0.40, 0.6] {
    #expect(moves.propose("divider", block: "one", ratio: value) == nil)
    #expect(h.requestedRatios["divider"] == value)
  }
  moves.acknowledge("divider", token: token, reply: ["payload": ["revision": 6]], on: h)
  moves.reconcile([dividerSession(5, ratio: 0.51)])
  #expect(h.requestedRatios["divider"] == 0.6)
  // A later edit from another viewer supersedes our own even if the
  // snapshot containing the exact requested ratio never arrives.
  moves.reconcile([dividerSession(7, ratio: 0.33)])
  #expect(h.requestedRatios.isEmpty)
  let second = try #require(moves.propose("divider", block: "one", ratio: 0.42))
  h.sessions = [dividerSession(8, ratio: 0.42)]
  moves.reconcile(h.sessions)
  moves.acknowledge("divider", token: second, reply: ["payload": ["revision": 8]], on: h)
  #expect(h.requestedRatios.isEmpty)
}

@Test @MainActor func dividerDropsStaleRequestsOnCloseFailureAndDetach() throws {
  let h = Saurus.Host("lab", "Lab", "")
  h.sessions = [dividerSession(2)]
  let moves = h.dividerMoves
  let old = try #require(moves.propose("divider", block: "one", ratio: 0.38))
  moves.reconcile([])
  #expect(moves.ratios.isEmpty)
  let next = try #require(moves.propose("divider", block: "one", ratio: 0.4))
  let failure: Object = ["error": ["message": "no matching split"]]
  moves.acknowledge("divider", token: old, reply: failure, on: h)
  #expect(moves.ratios["divider"] == 0.4)
  moves.acknowledge("divider", token: next, reply: failure, on: h)
  #expect(moves.ratios.isEmpty)
  _ = moves.propose("divider", block: "one", ratio: 0.44)
  h.detach("Disconnected")
  #expect(moves.ratios.isEmpty)
}

@Test func splitFocusMatchesNestedRexLayout() {
  let tree = joint("outer",
    joint("left", leaf("a"), joint("bottom", leaf("c"), leaf("e")), 0.6, vertical: true),
    joint("right", leaf("b"), leaf("d"), 0.35, vertical: true))
  let layer: Object = ["layout": tree, "blocks": ["a", "b", "c", "d", "e"].map(leaf)]
  let tab = Tab(["layers": [layer]])
  let order = ["a", "c", "e", "b", "d"]
  for (i, key) in order.enumerated() {
    let next = tab.paneTarget(from: key, action: "pane.focus_next", direction: "", wrap: true)
    let prev = tab.paneTarget(from: key, action: "pane.focus_previous", direction: "", wrap: true)
    #expect(next == order[(i + 1) % 5])
    #expect(prev == order[(i + 4) % 5])
  }
  #expect(tab.paneTarget(from: "a", action: "pane.focus_previous", direction: "", wrap: false) == "a")
  for (key, plain, wrapped) in [
    ("a", "--bc", "bcbc"), ("b", "a--d", "aead"), ("c", "-ae-", "daea"),
    ("d", "eb--", "ebcb"), ("e", "cbd-", "cbdb"),
  ] {
    for wrap in [false, true] {
      for (direction, expected) in zip(["left", "up", "right", "down"], wrap ? wrapped : plain) {
        let target = tab.paneTarget(from: key, action: "pane.focus", direction: direction, wrap: wrap)
        #expect(target == (expected == "-" ? key : String(expected)))
      }
    }
  }
  #expect(tab.paneTarget(from: "d", action: "pane.focus", direction: "left", wrap: false,
                         pending: ["left": 0.8, "right": 0.15]) == "a")
}

// scripts/check_pane_navigation.py supplies the same live views and
// destinations used in the cross-server comparison.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_PANE_MOVES"] != nil))
func comparePaneMoves() throws {
  let path = try #require(ProcessInfo.processInfo.environment["SAURUS_PANE_MOVES"])
  let data = try Data(contentsOf: URL(fileURLWithPath: path))
  let fixtures = try #require(JSONSerialization.jsonObject(with: data) as? [Object])
  try #require(!fixtures.isEmpty)
  for fixture in fixtures {
    let tab = Tab(fixture.object("tab"))
    let moves = fixture.rows("moves")
    try #require(!moves.isEmpty)
    for move in moves {
      let direction = move.text("direction")
      let action = ["next", "previous"].contains(direction) ? "pane.focus_" + direction : "pane.focus"
      let target = tab.paneTarget(from: move.text("from"), action: action, direction: direction,
                                  wrap: try #require(move["wrap"] as? Bool))
      #expect(target == move.text("to"), "Move \(move)")
    }
  }
}

@Test func floatingPaneFocusUsesVisibleAndPendingBounds() {
  func layer(_ id: String, _ x: Double, hidden: Bool = false) -> Object {
    ["kind": "floating", "layer_id": id, "bounds": [x, 0, 0.25, 0.5], "minimized": hidden,
     "layout": leaf(id), "blocks": [leaf(id)]]
  }
  let tab = Tab(["layers": [layer("a", 0), layer("b", 0.25, hidden: true),
                            layer("c", 0.5), layer("d", 0.75)]])
  #expect(tab.paneTarget(from: "a", action: "pane.focus_next", direction: "", wrap: false) == "c")
  #expect(tab.paneTarget(from: "a", action: "pane.focus", direction: "right", wrap: false) == "c")
  #expect(tab.paneTarget(from: "a", action: "pane.focus", direction: "right", wrap: false,
                         pendingBounds: ["d": [0.25, 0, 0.25, 0.5]]) == "d")
}
