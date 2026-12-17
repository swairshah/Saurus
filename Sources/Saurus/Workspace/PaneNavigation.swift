// Each Mac window has its own history. Resolve a pane by host and block
// when jumping, since tabs and sessions can move after the visit.
struct PaneAddress: Hashable {
  let host: String
  let block: String
}

struct PaneNavigation {
  struct Visit: Identifiable, Equatable {
    let id: Int
    let pane: PaneAddress
    let zoomed: Bool
    // nil is the normal tab list. Activity can group by priority or session.
    let priority: Bool?

    func matches(_ other: Visit) -> Bool {
      pane == other.pane && zoomed == other.zoomed && priority == other.priority
    }
  }

  private var visits: [Visit] = []
  private var position = -1
  private var nextID = 0
  var current: Visit? { visits.indices.contains(position) ? visits[position] : nil }

  mutating func visit(_ pane: PaneAddress, zoomed: Bool = false, priority: Bool? = nil) {
    let entry = Visit(id: nextID, pane: pane, zoomed: zoomed, priority: priority)
    guard !pane.block.isEmpty, current?.matches(entry) != true else { return }
    nextID += 1
    visits.removeSubrange((position + 1)...)
    visits.append(entry)
    if visits.count > 200 { visits.removeFirst() }
    position = visits.count - 1
  }

  func choices(forward: Bool, live: Set<PaneAddress>) -> [Visit] {
    guard let current else { return [] }
    var results = [Visit]()
    let delta = forward ? 1 : -1
    var index = position + delta
    while visits.indices.contains(index) {
      let candidate = visits[index]
      if live.contains(candidate.pane) && !candidate.matches(results.last ?? current) {
        results.append(candidate)
      }
      index += delta
    }
    return results
  }

  mutating func jump(to entry: Visit) -> Bool {
    guard let index = visits.firstIndex(of: entry) else { return false }
    position = index
    return true
  }

  mutating func step(forward: Bool, live: Set<PaneAddress>) -> PaneAddress? {
    guard let next = choices(forward: forward, live: live).first, jump(to: next) else { return nil }
    return next.pane
  }
}

struct NavigationTarget {
  let host: Host
  let sessionName: String
  let tab: Tab
  let pane: Block
}

extension Workspace {
  func recordLocation() {
    guard !restoringNavigation, let block, host.connected,
      !host.closingBlocks.contains(block.id)
    else { return }
    paneNavigation.visit(
      PaneAddress(host: host.id, block: block.id), zoomed: tab?.zoom == block.id,
      priority: activity ? activityPriority : nil)
  }

  var navigationTargets: [PaneAddress: NavigationTarget] {
    var result = [PaneAddress: NavigationTarget]()
    for h in hosts where h.connected && (!isQuick || h === host) {
      for session in sidebarSessions(on: h) {
        for tab in session.tabs {
          for pane in tab.blocks where !h.closingBlocks.contains(pane.id) {
            let key = PaneAddress(host: h.id, block: pane.id)
            result[key] = NavigationTarget(
              host: h, sessionName: session.label, tab: tab, pane: pane)
          }
        }
      }
    }
    return result
  }

  func stepThroughPanes(forward: Bool) {
    let targets = navigationTargets
    guard let next = paneNavigation.choices(forward: forward, live: Set(targets.keys)).first,
      let target = targets[next.pane]
    else { return }
    navigate(to: next, target: target)
  }

  func navigate(to visit: PaneNavigation.Visit, target: NavigationTarget? = nil) {
    guard let destination = target ?? navigationTargets[visit.pane],
      destination.host.hasPane(visit.pane.block), paneNavigation.jump(to: visit)
    else { return }
    restoringNavigation = true
    defer { restoringNavigation = false }
    activityPopup = nil
    if let priority = visit.priority, !horizontal && !isQuick {
      activityPriority = priority
      sidebar = true
      activity = true
    } else {
      activity = false
    }
    revealHost(destination.host)
    select(destination.host, destination.tab, block: visit.pane.block, restoringZoom: visit.zoomed)
  }
}
