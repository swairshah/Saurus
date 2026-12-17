import SwiftUI

enum CloseTarget: Hashable {
  case pane(String), tab(String), session(String)
}

// Resolve an entire selection before sending the first request. While the
// review is open another client can split, move or replace a tab.
struct CloseScope {
  let target: CloseTarget
  let session: Session
  let tab: Tab?
  let blocks: [Block]

  @MainActor init?(_ target: CloseTarget, on host: Host) {
    self.target = target
    switch target {
    case .session(let id):
      guard let s = host.sessions.first(where: { $0.id == id }) else { return nil }
      session = s
      tab = s.tab
      blocks = s.tabs.flatMap(\.blocks)
    case .tab(let id):
      guard let s = host.sessions.first(where: { $0.tabs.contains { $0.id == id } }),
        let t = s.tabs.first(where: { $0.id == id }) else { return nil }
      session = s
      tab = t
      blocks = t.blocks
    case .pane(let id):
      guard let s = host.sessions.first(where: { $0.tabs.contains { $0.blocks.contains { $0.id == id } } }),
        let t = s.tabs.first(where: { $0.blocks.contains { $0.id == id } }),
        let pane = t.blocks.first(where: { $0.id == id }) else { return nil }
      session = s
      tab = t
      blocks = [pane]
    }
    guard blocks.allSatisfy({ !host.closingBlocks.contains($0.id) }) else { return nil }
  }

  func matches(_ old: CloseScope) -> Bool {
    guard session.id == old.session.id, target == old.target,
      Set(blocks.map(\.id)) == Set(old.blocks.map(\.id)) else { return false }
    if case .session = target {
      return Set(session.tabs.map(\.id)) == Set(old.session.tabs.map(\.id))
    }
    return tab?.id == old.tab?.id
  }
}

struct CloseReview: Identifiable {
  struct Program: Identifiable {
    let pane: Block
    let reason: String
    var id: String { pane.id }
  }
  let id = UUID()
  let host: Host
  let generation: UInt64
  let scopes: [CloseScope]
  let programs: [Program]
  var anchor: CloseTarget { scopes[scopes.count - 1].target }
  var title: String {
    switch anchor {
    case .session: return "Close Session?"
    case .tab: return scopes.count == 1 ? "Close Tab?" : "Close \(scopes.count) Tabs?"
    case .pane: return scopes.count == 1 ? "Close Pane?" : "Close \(scopes.count) Panes?"
    }
  }

  @MainActor init?(_ ws: Workspace, _ h: Host, _ targets: [CloseTarget]) {
    guard h.connected, ws.hosts.contains(where: { $0 === h }), !targets.isEmpty else { return nil }
    host = h
    generation = h.connectionGeneration
    scopes = targets.compactMap { CloseScope($0, on: h) }
    guard scopes.count == targets.count else { return nil }
    programs = scopes.flatMap { scope in
      scope.blocks.compactMap { pane -> Program? in
        let reason: String
        switch pane.state {
        case "working": reason = "Working"
        case "blocked": reason = "Blocked"
        case "error": reason = "Failed"
        case "done": reason = "Done"
        default:
          if ws.paneUnread(h, pane) || ws.unread.contains(pane.window) {
            reason = "Unread"
          } else if h.unseenOutput.contains(pane.id) {
            reason = "New output"
          } else {
            return nil
          }
        }
        return Program(pane: pane, reason: reason)
      }
    }
  }
}

extension Workspace {
  func closeItem(_ h: Host, tab id: String = "", pane: String = "", session sid: String = "") {
    requestClose(h, [!sid.isEmpty ? .session(sid) : !pane.isEmpty ? .pane(pane) : .tab(id)])
  }

  func requestClose(_ h: Host, _ targets: [CloseTarget]) {
    guard pendingClose == nil, let review = CloseReview(self, h, targets) else { return }
    if review.programs.isEmpty {
      commitClose(review)
    } else {
      tabTooltip.dismiss()
      endSequence()
      pendingClose = review
    }
  }

  func cancelClose() {
    pendingClose = nil
    focus()
  }

  func confirmClose() {
    guard let review = pendingClose else { return }
    cancelClose()
    let h = review.host
    guard review.generation == h.connectionGeneration,
      let live = CloseReview(self, h, review.scopes.map(\.target)),
      zip(live.scopes, review.scopes).allSatisfy({ $0.matches($1) })
    else {
      show("The selection changed. Nothing was closed.")
      return
    }
    // A previously quiet pane may have started work while the card was open.
    if !Set(live.programs.map(\.id)).isSubset(of: review.programs.map(\.id)) {
      pendingClose = live
      return
    }
    commitClose(live)
  }

  private func commitClose(_ review: CloseReview) {
    if host === review.host, let selection = tabSelection,
      review.scopes.contains(where: { $0.target == .tab(selection.anchor) })
    {
      tabSelection = nil
    }
    for scope in review.scopes { sendClose(review.host, scope) }
  }

  func visitClosingProgram(_ id: String) {
    guard let review = pendingClose, review.programs.contains(where: { $0.id == id }) else { return }
    cancelClose()
    let h = review.host
    guard hosts.contains(where: { $0 === h }), h.connected, review.generation == h.connectionGeneration,
      let tab = h.sessions.flatMap(\.tabs).first(where: { $0.blocks.contains { $0.id == id } })
    else { return }
    if activityPopup != nil { dismissActivityPopup() }
    collapsed.remove(h.id)
    if let sid = tab.focused?.session { collapsed.remove(sid) }
    select(h, tab, block: id)
  }
}

private struct CloseAnchor: PreferenceKey {
  struct Source {
    let bounds: Anchor<CGRect>
    let edge: Edge?
  }

  static var defaultValue: Source? { nil }
  static func reduce(value: inout Source?, nextValue: () -> Source?) {
    // Prefer the Activity row over the much larger underlying terminal pane.
    if let next = nextValue(), value?.edge == nil { value = next }
  }
}

extension View {
  func closeAnchor(_ ws: Workspace, _ h: Host, _ target: CloseTarget, edge: Edge? = nil) -> some View {
    anchorPreference(key: CloseAnchor.self, value: .bounds) { bounds in
      guard let review = ws.pendingClose, review.host === h, review.anchor == target else { return nil }
      return .init(bounds: bounds, edge: edge)
    }
  }

  func closeConfirmation(_ ws: Workspace) -> some View {
    overlayPreferenceValue(CloseAnchor.self) { source in
      if let review = ws.pendingClose {
        GeometryReader { proxy in
          let visible = CGRect(origin: .zero, size: proxy.size)
          let rect = source.map { proxy[$0.bounds].intersection(visible) } ?? .null
          let card = CloseReviewCard(ws: ws, review: review, height: proxy.size.height)
          ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { ws.cancelClose() }
            if !rect.isEmpty, let edge = source?.edge {
              TabTooltipPlacement(row: rect, edge: edge) {
                card.overlay {
                  GeometryReader { box in
                    let frame = box.frame(in: .named("closeReview"))
                    let horizontal = edge == .leading || edge == .trailing
                    let x = max(15, min(frame.width - 15, rect.midX - frame.minX))
                    let y = max(15, min(frame.height - 15, rect.midY - frame.minY))
                    Rectangle().fill(ws.raisedSurface).frame(width: 9, height: 9)
                      .rotationEffect(.degrees(45))
                      .position(
                        x: horizontal ? (edge == .leading ? frame.width : 0) : x,
                        y: horizontal ? y : (edge == .top ? frame.height : 0))
                  }.allowsHitTesting(false)
                }
              }
            } else {
              let x = rect.isEmpty ? visible.midX : rect.midX
              let y = rect.isEmpty ? visible.midY : rect.midY
              card.position(
                x: min(visible.maxX - 144, max(144, x)),
                y: min(visible.maxY - card.halfHeight, max(card.halfHeight, y)))
            }
          }
          .coordinateSpace(name: "closeReview")
          .id(review.id)
        }
      }
    }
  }
}

struct CloseReviewCard: View {
  let ws: Workspace
  let review: CloseReview
  let height: CGFloat
  @State private var hovered: String?
  private var limit: CGFloat { max(34, min(height - 110, 204)) }
  var halfHeight: CGFloat { min(height, 110 + min(CGFloat(review.programs.count) * 34, limit)) / 2 }

  private var rows: some View {
    VStack(spacing: 0) {
      ForEach(review.programs) { item in
        Button { ws.visitClosingProgram(item.id) } label: {
          HStack(spacing: 8) {
            ProgramIcon(ws: ws, block: item.pane, selected: false, focused: false, host: review.host)
              .frame(width: 20)
            Text(verbatim: item.pane.program.nonempty ?? item.pane.name)
              .fontWeight(.medium).lineLimit(1)
            Spacer(minLength: 0)
            Text(verbatim: item.reason).font(.caption).foregroundStyle(ws.ink.opacity(0.68))
              .fixedSize()
            Image(systemName: "chevron.right").font(.caption2.bold()).opacity(0.5)
          }
          .padding(.horizontal, 8).frame(height: 34).contentShape(Rectangle())
          .background(ws.ink.opacity(hovered == item.id ? 0.1 : 0.045), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { over in hovered = over ? item.id : nil }
        .accessibilityHint("Go to this pane and cancel closing")
      }
    }
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: review.title).font(.headline).padding(.horizontal, 4)
      if CGFloat(review.programs.count) * 34 <= limit {
        rows
      } else {
        ScrollView { rows }.frame(height: limit)
      }
      HStack(spacing: 8) {
        Spacer()
        Button("Cancel", action: ws.cancelClose).buttonStyle(.bordered)
        Button("Close", role: .destructive, action: ws.confirmClose)
          .buttonStyle(.borderedProminent).tint(.red)
      }
    }
    .font(.system(size: 13)).foregroundStyle(ws.ink)
    .padding(12).frame(width: 270)
    .background(ws.raisedSurface, in: shape)
    .overlay(shape.strokeBorder(ws.ink.opacity(0.14), lineWidth: 0.6))
    .contentShape(shape)
    .compositingGroup()
    .shadow(color: .black.opacity(ws.dark ? 0.4 : 0.17), radius: 10, y: 4)
    .accessibilityElement(children: .contain)
  }
}
