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
