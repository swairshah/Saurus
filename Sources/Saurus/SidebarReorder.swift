import SwiftUI

// The sidebar and its hit testing share one grid, including session headings.
struct SidebarGrid: Equatable {
  static let key = "interface.window.sidebar_text_size"
  static let limits = 13...15
  static let top: CGFloat = 44
  static let footer: CGFloat = 49
  let points: Int

  init(_ size: Int = 13) {
    points = min(Self.limits.upperBound, max(Self.limits.lowerBound, size))
  }

  @MainActor static func systemSize() -> Int {
    // The system text size follows the body font. Finder's sidebar icon
    // preference can give NSOutlineView a different row size on the same Mac.
    Int(NSFont.preferredFont(forTextStyle: .body).pointSize.rounded())
  }

  var font: CGFloat { CGFloat(points) }
  var scale: CGFloat { font / 13 }
  var iconWidth: CGFloat { points == 15 ? 22 : 20 }
  var row: CGFloat { (30 * scale).rounded() }
  var heading: CGFloat { 30 + 2 * (font - 13) }
  var gap: CGFloat { 2 }
  var pitch: CGFloat { row + gap }
  // At 13 pt the host label sits 46 pt after the last tab and 26 pt
  // before its first session. Keep the full row available for clicking.
  var host: CGFloat { row - 8 }
  var hostLabelInset: CGFloat { 4 * scale }
  // Extra separation between machines, outside the draggable session grid.
  var hostSpacing: CGFloat { pitch / 2 }
}

extension Workspace {
  var sidebarGrid: SidebarGrid {
    SidebarGrid(prefs[SidebarGrid.key].flatMap(Int.init) ?? systemSidebarSize)
  }
}

// Hold the original geometry fixed while the pointer moves. Changing the
// actual list during a drag would invalidate the gesture's source view.
struct SidebarReorder {
  struct Row: Equatable {
    let id, session: String
    let height: CGFloat
  }
  struct Move: Equatable {
    let id, session, destination: String
    let before: String?
    var isGroup: Bool { id == session }
    var method: String {
      if isGroup { return "session.move" }
      return destination == session ? "session.move_window" : "session.transfer_window"
    }
    func parameters(selected: String?) -> Object {
      var args: Object = ["session_id": session]
      if !isGroup {
        args["window_id"] = id
        if destination != session {
          args["to_session_id"] = destination
          args["focus"] = id == selected
        }
      }
      if let before { args[isGroup ? "before_session_id" : "before_window_id"] = before }
      return args
    }
  }

  let host: String
  let generation: UInt64
  let rows: [Row]
  let selection: TabSelection?
  private let positions: [String: Int]
  let source: Int
  var index: Int
  var distance: CGFloat = 0
  var scrollStart: CGFloat = 0
  var pointer: CGPoint = .zero
  var origin: Row { rows[source] }
  var group: Bool { origin.id == origin.session }

  init?(
    host: String, generation: UInt64, sessions: [Session], collapsed: Set<String>,
    id: String, group: Bool, horizontal: Bool, grid: SidebarGrid = SidebarGrid(),
    selection: TabSelection? = nil
  ) {
    self.host = host
    self.generation = generation
    self.selection = selection
    if let selection {
      guard !group, !horizontal, selection.host == host, selection.generation == generation,
        selection.ids.contains(id),
        let session = sessions.first(where: { $0.id == selection.session }),
        let start = session.tabs.firstIndex(where: { $0.id == selection.ids.first }),
        session.tabs.dropFirst(start).prefix(selection.ids.count).map(\.id) == selection.ids
      else { return nil }
    }
    var list = [Row]()
    for s in sessions {
      let visible = !horizontal && !collapsed.contains(s.id)
      // The empty session's New Tab row travels with its heading. It is
      // never itself a tab or a drag destination with a window ID.
      let tabCount = visible ? (s.tabs.isEmpty ? 1 : group ? s.tabs.count : 0) : 0
      let height = grid.heading + grid.gap + grid.pitch * CGFloat(tabCount)
      list.append(Row(id: s.id, session: s.id, height: height))
      if !group && visible {
        // A contiguous selection occupies a single gap, regardless of which
        // member the pointer grabbed. The other rows move by the full height.
        for tab in s.tabs {
          if let selection, s.id == selection.session, selection.ids.contains(tab.id) {
            if tab.id == id {
              list.append(
                Row(id: id, session: s.id, height: CGFloat(selection.ids.count) * grid.pitch))
            }
          } else {
            list.append(Row(id: tab.id, session: s.id, height: grid.pitch))
          }
        }
      }
    }
    var positions = [String: Int]()
    for (index, row) in list.enumerated() { positions[row.id] = index }
    guard let start = positions[id] else { return nil }
    self.positions = positions
    self.rows = list
    source = start
    index = start
  }

  mutating func move(by delta: CGFloat) {
    distance = delta
    index = source
    let direction = delta < 0 ? -1 : 1
    var remaining = abs(delta)
    while rows.indices.contains(index + direction) {
      let next = index + direction
      if !group && next == 0 { break }
      let height = rows[next].height
      if remaining < height / 2 { break }
      remaining -= height
      index = next
    }
  }
  func lifts(_ id: String) -> Bool { origin.id == id || selection?.ids.contains(id) == true }

  func displacement(_ id: String) -> CGFloat {
    if lifts(id) { return distance }
    guard let row = positions[id] else { return 0 }
    if source < row && row <= index { return -origin.height }
    if index <= row && row < source { return origin.height }
    return 0
  }
  var result: Move? {
    guard index != source else { return nil }
    var rest = rows
    rest.remove(at: source)
    let next = index < rest.count ? rest[index] : nil
    let target = group ? origin.session : rest[index - 1].session
    let anchor = group || next?.session == target ? next?.id : nil
    return Move(id: origin.id, session: origin.session, destination: target, before: anchor)
  }
}

extension Session {
  func adjacentMove(_ id: String, forward: Bool, count: Int = 1) -> SidebarReorder.Move? {
    guard count > 0, count < tabs.count, let i = tabs.firstIndex(where: { $0.id == id }),
      i <= tabs.count - count
    else { return nil }
    // Wrap among insertion positions after lifting the selection. The
    // server needs an anchor from the original order, outside the range.
    let slots = tabs.count - count + 1
    let target = (i + (forward ? 1 : -1) + slots) % slots
    let anchor = target > i ? target + count : target
    return SidebarReorder.Move(
      id: id, session: self.id, destination: self.id,
      before: tabs.indices.contains(anchor) ? tabs[anchor].id : nil)
  }
}

extension Workspace {
  func tabSession(_ id: String, on h: Host) -> Session? {
    sidebarSessions(on: h).first { $0.tabs.contains { $0.id == id } }
  }

  func stepTab(_ id: String, on h: Host, forward: Bool) {
    guard let move = tabSession(id, on: h)?.adjacentMove(id, forward: forward) else { return }
    commitSidebarMove(move, on: h)
  }

  @discardableResult
  func transferTab(_ id: String, on h: Host, to destination: String) -> Bool {
    guard let source = tabSession(id, on: h), source.id != destination,
      sidebarSessions(on: h).contains(where: { $0.id == destination })
    else { return false }
    let move = SidebarReorder.Move(
      id: id, session: source.id, destination: destination, before: nil)
    return commitSidebarMove(move, on: h)
  }

  @discardableResult
  func commitSidebarMove(_ drag: SidebarReorder) -> Bool {
    guard let h = hosts.first(where: { $0.id == drag.host }), h.connected,
      h.connectionGeneration == drag.generation, let change = drag.result,
      let current = SidebarReorder(
        host: h.id, generation: h.connectionGeneration, sessions: sidebarSessions(on: h),
        collapsed: collapsed, id: change.id, group: change.isGroup, horizontal: horizontal,
        grid: sidebarGrid, selection: drag.selection),
      current.rows == drag.rows, h.bridge != nil
    else { return false }
    if let range = drag.selection {
      guard h === host, range == tabSelection, range.matches(h) else { return false }
      moveRange(range, to: change.destination, before: change.before)
      return true
    }
    return commitSidebarMove(change, on: h)
  }

  @discardableResult
  private func commitSidebarMove(_ change: SidebarReorder.Move, on h: Host) -> Bool {
    guard h.connected, hosts.contains(where: { $0 === h }), let bridge = h.bridge else {
      return false
    }
    let selected = host === h ? tab?.id : nil
    if change.destination != change.session && selected == change.id {
      collapsed.remove(change.destination)
    }
    let token = UUID().uuidString
    h.routes[token] = { [weak self, weak h] response in
      guard let self, let h, let error = response.object("error").text("message").nonempty else {
        return
      }
      self.show(error)
      h.call("saurus.state") { [weak self, weak h] state in
        if let self, let h { self.receive(state, h) }
      }
    }
    bridge.send(change.method, change.parameters(selected: selected), id: token)
    // Keep the gap closed until the server's snapshot comes back. A transfer
    // also changes block ownership, so let the server supply that new view.
    if change.isGroup, let i = h.sessions.firstIndex(where: { $0.id == change.id }) {
      let item = h.sessions.remove(at: i)
      let j = h.sessions.firstIndex { $0.id == change.before } ?? h.sessions.count
      h.sessions.insert(item, at: j)
    } else if change.session == change.destination,
      let s = h.sessions.firstIndex(where: { $0.id == change.session }),
      let i = h.sessions[s].tabs.firstIndex(where: { $0.id == change.id })
    {
      let item = h.sessions[s].tabs.remove(at: i)
      let j = h.sessions[s].tabs.firstIndex { $0.id == change.before } ?? h.sessions[s].tabs.count
      h.sessions[s].tabs.insert(item, at: j)
    }
    objectWillChange.send()
    return true
  }
}

struct SidebarShift: ViewModifier {
  let offset: CGFloat
  let lifted: Bool
  let animation: Animation?
  func body(content: Content) -> some View {
    content
      .offset(y: offset)
      .animation(lifted ? nil : animation, value: offset)
      .zIndex(lifted ? 2 : 0)
  }
}

struct SystemTabDrag: ViewModifier {
  let enabled: Bool
  let id: String
  @ViewBuilder func body(content: Content) -> some View {
    if enabled { content.draggable(id) } else { content }
  }
}

struct SidebarViewport: Equatable {
  var visible: CGRect = .zero
  var height: CGFloat = 0
  var maximum: CGFloat { max(0, height - visible.height) }

  func speed(at pointer: CGPoint) -> CGFloat {
    guard visible.height > 0, (-10...visible.width + 10).contains(pointer.x) else { return 0 }
    let zone: CGFloat = 26
    let sign: CGFloat = pointer.y < visible.height / 2 ? -1 : 1
    guard sign < 0 ? visible.minY > 0 : visible.minY < maximum else { return 0 }
    let inset = sign < 0 ? pointer.y : visible.height - pointer.y
    guard inset < zone else { return 0 }
    // Points per second. Slow down on the inside of the edge band so a
    // single row can be nudged into view, then accelerate toward the edge.
    return sign * (90 + 450 * min(1, 1 - inset / zone))
  }
}

extension Sidebar {
  var canReorder: Bool { !ws.activity && ws.filter.isEmpty && !ws.filtering }
  func shift(_ h: Host, _ id: String, group: Bool) -> SidebarShift {
    guard let drag, drag.host == h.id, drag.group == group else {
      return SidebarShift(offset: 0, lifted: false, animation: nil)
    }
    return SidebarShift(
      offset: drag.displacement(id), lifted: drag.lifts(id), animation: ws.layoutAnimation)
  }
  func dragging(_ h: Host, _ id: String) -> Bool {
    drag?.host == h.id && drag?.lifts(id) == true
  }
  func reorder(_ h: Host, _ id: String, group: Bool) -> some Gesture {
    DragGesture(minimumDistance: 4, coordinateSpace: .named("sidebarList"))
      .updating($tracking) { _, state, _ in state = true }
      .onChanged { value in
        guard canReorder, !dragCancelled, h.connected else { return }
        if drag == nil {
          drag = SidebarReorder(
            host: h.id, generation: h.connectionGeneration,
            sessions: ws.sidebarSessions(on: h), collapsed: ws.collapsed, id: id,
            group: group, horizontal: ws.horizontal, grid: ws.sidebarGrid,
            selection: group ? nil : ws.rangeIncluding(h, id))
          guard drag != nil else { return }
          drag?.scrollStart = viewport.visible.minY
          let pending = $drag
          let cancelled = $dragCancelled
          ws.cancelSidebarDrag = { [weak ws = self.ws] in
            cancelled.wrappedValue = true
            pending.wrappedValue = nil
            ws?.cancelSidebarDrag = nil
          }
        }
        guard dragging(h, id), var current = drag else { return }
        current.pointer = value.location
        current.move(by: value.translation.height + viewport.visible.minY - current.scrollStart)
        drag = current
      }
      .onEnded { value in
        guard dragging(h, id), var current = drag else { return }
        defer {
          drag = nil
          ws.cancelSidebarDrag = nil
        }
        guard canReorder, !dragCancelled, value.location.x >= -10, value.location.x <= ws.width + 10
        else { return }
        current.move(by: value.translation.height + viewport.visible.minY - current.scrollStart)
        ws.commitSidebarMove(current)
      }
  }

  var scrollSpeed: CGFloat {
    drag.map { viewport.speed(at: $0.pointer) } ?? 0
  }
  var scrollDirection: Int {
    let speed = scrollSpeed
    return speed < 0 ? -1 : speed > 0 ? 1 : 0
  }
  func autoScroll() async {
    let direction = scrollDirection
    guard direction != 0 else { return }
    var last = ProcessInfo.processInfo.systemUptime
    while !Task.isCancelled {
      do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
      guard direction == scrollDirection else { return }
      let now = ProcessInfo.processInfo.systemUptime
      let advance = scrollSpeed * min(now - last, 0.05)
      last = now
      scrollPosition.scrollTo(y: min(viewport.maximum, max(0, viewport.visible.minY + advance)))
    }
  }
}
