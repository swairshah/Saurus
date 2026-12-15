// Each Mac window has its own history, including changes of host. A tab or
// session move does not invalidate a destination if its pane is still alive.
struct PaneAddress: Hashable {
  let host: String
  let block: String
}

struct PaneNavigation {
  private var visits: [PaneAddress] = []
  private var position = -1

  mutating func visit(_ pane: PaneAddress) {
    guard !pane.block.isEmpty, position < 0 || visits[position] != pane else { return }
    visits.removeSubrange((position + 1)...)
    visits.append(pane)
    if visits.count > 200 { visits.removeFirst() }
    position = visits.count - 1
  }

  mutating func step(forward: Bool, live: Set<PaneAddress>) -> PaneAddress? {
    guard position >= 0 else { return nil }
    let delta = forward ? 1 : -1
    var index = position + delta
    while visits.indices.contains(index) {
      let destination = visits[index]
      if destination != visits[position] && live.contains(destination) {
        position = index
        return destination
      }
      index += delta
    }
    return nil
  }
}

extension Workspace {
  func stepThroughPanes(forward: Bool) {
    var destinations = [PaneAddress: (Host, Int, Int)]()
    for h in hosts where h.connected && (!isQuick || h === host) {
      for (i, session) in h.sessions.enumerated() {
        if isQuick && session.id != h.active { continue }
        for (j, tab) in session.tabs.enumerated() {
          for pane in tab.blocks {
            destinations[PaneAddress(host: h.id, block: pane.id)] = (h, i, j)
          }
        }
      }
    }
    guard let next = paneNavigation.step(forward: forward, live: Set(destinations.keys)),
      let (h, i, j) = destinations[next]
    else { return }
    // select() refreshes before the asynchronous server snapshot returns.
    // Reflect the destination immediately so the old focus isn't re-recorded.
    h.sessions[i].tabs[j].focus = next.block
    select(h, h.sessions[i].tabs[j], block: next.block)
  }
}
