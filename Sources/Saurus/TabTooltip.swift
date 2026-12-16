import SwiftUI

/// Built only for a hovered row, from the same snapshot as the sidebar.
struct TabTooltip {
  struct Row {
    let name, icon, state, message, path: String
    let progress: Int?
    let depth: Int
  }

  let title: TerminalTitle
  let rows: [Row]
  let total: Int

  @MainActor init(_ ws: Workspace, host: Host, tab: Tab) {
    let panes = tab.blocks.filter { !host.closingBlocks.contains($0.id) }
    let display = ws.displayTitle(tab)
    if tab.label.isEmpty, let pane = tab.focused, pane.label.isEmpty,
      let name = pane.statusRows.first(where: { $0.text("id").isEmpty })?.text("title").nonempty
        ?? pane.statusTitle.nonempty, pane.title == pane.statusTitle
    {
      title = TerminalTitle(name: name)
    } else {
      title = display
    }
    guard
      panes.count > 1
        || panes.contains(where: {
          !$0.state.isEmpty || $0.statusCount > 0 || !$0.message.isEmpty
            || !tab.label.isEmpty || !$0.label.isEmpty
        })
    else {
      rows = []
      total = 0
      return
    }

    total = panes.reduce(0) { $0 + max(1, $1.statusCount, $1.statusRows.count) }
    var items = [Row]()
    for pane in panes {
      let fallback = ws.displayTitle(pane).name
      let icon = host.icon(for: pane)
      let path = pane.cwd.shortPath
      if pane.statusRows.isEmpty {
        items.append(
          Row(
            name: fallback, icon: icon, state: pane.state,
            message: pane.message == fallback ? "" : pane.message, path: path,
            progress: pane.progress, depth: 0))
      } else {
        // The empty ID is the root. A named record can outlive its parent.
        let ids = Set(pane.statusRows.map { $0.text("id") })
        for (index, record) in pane.statusRows.enumerated() {
          let id = record.text("id")
          let depth =
            ids.filter { !$0.isEmpty && id.hasPrefix($0 + "/") }.count
            + (ids.contains("") && !id.isEmpty ? 1 : 0)
          let app = record.text("effective_app").nonempty ?? record.text("app")
          let name =
            record.text("title").nonempty ?? id.split(separator: "/").last.map(String.init)
            ?? fallback
          let slug = ProgramArtwork.slug(program: app)
          let message = record.text("msg")
          items.append(
            Row(
              name: name, icon: slug == "shell" ? icon : slug, state: record.text("state"),
              message: message == name ? "" : message, path: index == 0 ? path : "",
              progress: record["progress"] as? Int, depth: min(3, depth)))
        }
      }
      if items.count >= 8 { break }
    }
    rows = Array(items.prefix(8))
  }
}

// After the first dwell, let the pointer cross the gaps between adjacent rows
// without waiting again. Each window has its own timer and dismissal state.
@MainActor final class TabTooltipHover: ObservableObject {
  @Published private(set) var visible: UUID?
  private var current: UUID?
  private var pending: Task<Void, Never>?
  private var warmUntil: ContinuousClock.Instant?
  private var deadline: ContinuousClock.Instant?

  func enter(_ id: UUID, at now: ContinuousClock.Instant = .now) {
    let warm = visible != nil || warmUntil.map { now < $0 } == true
    pending?.cancel()
    current = id
    // Count from entry even if another AppKit event delays the timer task.
    let due = now + .milliseconds(warm ? 55 : 450)
    deadline = due
    pending = Task { [weak self] in
      try? await Task.sleep(until: due, clock: .continuous)
      guard !Task.isCancelled, self?.current == id else { return }
      self?.revealIfDue(at: .now)
    }
  }

  func revealIfDue(at now: ContinuousClock.Instant) {
    guard let due = deadline, now >= due, let current else { return }
    deadline = nil
    visible = current
  }

  func leave(_ id: UUID, at now: ContinuousClock.Instant = .now) {
    if visible == id {
      warmUntil = now + .milliseconds(350)
      visible = nil
    }
    if current == id {
      pending?.cancel()
      pending = nil
      deadline = nil
      current = nil
    }
  }

  func dismiss() {
    guard current != nil || visible != nil || warmUntil != nil else { return }
    pending?.cancel()
    pending = nil
    deadline = nil
    current = nil
    if visible != nil { visible = nil }
    warmUntil = nil
  }
}

private struct TabTooltipSource: PreferenceKey {
  struct Source {
    let bounds: Anchor<CGRect>
    let edge: Edge
    let tooltip: TabTooltip
  }
  static var defaultValue: Source? { nil }
  static func reduce(value: inout Source?, nextValue: () -> Source?) {
    if let next = nextValue() { value = next }
  }
}

struct TabTooltipAnchor: View {
  let ws: Workspace
  @ObservedObject var hover: TabTooltipHover
  let host: Host
  let tab: Tab
  let horizontal: Bool
  @Environment(\.appearsActive) private var active
  @State private var id = UUID()

  var body: some View {
    Color.clear.allowsHitTesting(false)
      .onAppear { if active { hover.enter(id) } }
      .onDisappear { hover.leave(id) }
      .onChange(of: active) { _, active in
        if active { hover.enter(id) } else { hover.dismiss() }
      }
      .anchorPreference(key: TabTooltipSource.self, value: .bounds) { anchor in
        guard hover.visible == id, active else { return nil }
        let edge: Edge =
          horizontal
          ? (ws.bottomToolbar ? .top : .bottom)
          : (ws.sidebarOnRight ? .leading : .trailing)
        return .init(bounds: anchor, edge: edge, tooltip: TabTooltip(ws, host: host, tab: tab))
      }
  }
}

extension View {
  // Resolve above both the clipped sidebar scroll view and native terminal.
  func tabTooltips(_ ws: Workspace) -> some View {
    overlayPreferenceValue(TabTooltipSource.self) { source in
      if let source, ws.pendingClose == nil, !ws.canvas, ws.activityPopup == nil, ws.palette == nil, ws.hostEditor == nil {
        GeometryReader { proxy in
          let rect = proxy[source.bounds]
          if rect.intersects(CGRect(origin: .zero, size: proxy.size)) {
            TabTooltipPlacement(row: rect, edge: source.edge) {
              TabTooltipCard(ws: ws, tooltip: source.tooltip, height: proxy.size.height)
            }
          }
        }.allowsHitTesting(false).accessibilityHidden(true)
      }
    }
  }
}

struct TabTooltipPlacement: Layout {
  let row: CGRect
  let edge: Edge

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func origin(in bounds: CGRect, size: CGSize) -> CGPoint {
    var x = row.minX
    var y = row.minY
    switch edge {
    case .trailing: x = row.maxX + 4
    case .leading: x = row.minX - size.width - 4
    case .bottom: y = row.maxY + 4
    case .top: y = row.minY - size.height - 4
    }
    return CGPoint(
      x: max(8, min(x, bounds.width - size.width - 8)) + bounds.minX,
      y: max(8, min(y, bounds.height - size.height - 8)) + bounds.minY)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard let card = subviews.first else { return }
    let width = min(card.sizeThatFits(.unspecified).width.rounded(.up), 280, bounds.width - 16)
    let size = card.sizeThatFits(ProposedViewSize(width: width, height: nil))
    card.place(at: origin(in: bounds, size: size), proposal: ProposedViewSize(size))
  }
}

struct TabTooltipCard: View {
  let ws: Workspace
  let tooltip: TabTooltip
  let height: CGFloat

  var body: some View {
    // Reserve space for the heading and overflow count. On short windows
    // shorten the summaries before dropping entire panes.
    let limit = max(1, min(8, Int((height - 80) / 43)))
    let count = min(limit, tooltip.rows.count)
    let lines = max(0, min(5, Int((height - 80) / CGFloat(max(1, count)) - 43) / 14))
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 3) {
        Text(verbatim: tooltip.title.name).fontWeight(.semibold).layoutPriority(1)
        if !tooltip.title.path.isEmpty {
          Text(verbatim: tooltip.title.path).foregroundStyle(ws.ink.opacity(0.62))
            .truncationMode(.middle)
        }
      }.font(.system(size: 12, weight: .medium)).lineLimit(1).padding(.horizontal, 7)
      ForEach(0..<count, id: \.self) { index in
        let row = tooltip.rows[index]
        detail(row, lines: lines)
          .background(alignment: .leading) {
            if index + 1 < count && tooltip.rows[index + 1].depth > row.depth {
              Rectangle().fill(ws.ink.opacity(0.18)).frame(width: 1).padding(.top, 16)
                .offset(x: CGFloat(row.depth) * 16 + 5.5)
            }
          }
      }
      if tooltip.total > count {
        Text("+\(tooltip.total - count) more").padding(.leading, 18)
      }
    }
    .font(.system(size: 11, weight: .medium)).foregroundStyle(ws.ink)
    .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, count == 0 ? 6 : 10)
    .background(ws.raisedSurface, in: shape)
    .overlay(shape.strokeBorder(ws.ink.opacity(0.12), lineWidth: 0.6))
    .compositingGroup()
    .shadow(color: .black.opacity(ws.dark ? 0.30 : 0.14), radius: 7, y: 3)
    .shadow(color: .black.opacity(0.07), radius: 1.5, y: 1)
  }

  private func detail(_ row: TabTooltip.Row, lines: Int) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 5) {
        if let glyph = ProgramArtwork.image(row.icon, glyph: true) {
          Image(nsImage: glyph).renderingMode(.template).resizable().interpolation(.high)
            .scaledToFit().frame(width: 13, height: 13)
        } else {
          Image(systemName: "terminal").frame(width: 13, height: 13)
        }
        Text(verbatim: row.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        Spacer(minLength: 3)
        if ["working", "running"].contains(row.state) {
          if let progress = row.progress {
            Text("\(progress)%").monospacedDigit().fixedSize()
          } else {
            Image(systemName: "ellipsis").fontWeight(.bold).foregroundStyle(ws.ink.opacity(0.3))
          }
        } else if !row.state.isEmpty {
          Text(verbatim: row.state.capitalized).fontWeight(.semibold)
            .foregroundStyle(ws.ink.opacity(0.8)).fixedSize()
        }
      }
      if !row.message.isEmpty && lines > 0 {
        Text(verbatim: row.message).lineLimit(lines).padding(.leading, 18)
          .foregroundStyle(ws.ink.opacity(0.8))
      }
      if !row.path.isEmpty {
        Text(verbatim: row.path).lineLimit(1).truncationMode(.middle).padding(.leading, 18)
          .foregroundStyle(ws.ink.opacity(0.8))
      }
    }.padding(.leading, CGFloat(row.depth) * 16)
      .overlay(alignment: .topLeading) {
        if row.depth > 0 {
          Path { path in
            let x = CGFloat(row.depth - 1) * 16 + 6
            path.move(to: CGPoint(x: x, y: -8))
            path.addLine(to: CGPoint(x: x, y: 4))
            path.addQuadCurve(to: CGPoint(x: x + 3, y: 7), control: CGPoint(x: x, y: 7))
            path.addLine(to: CGPoint(x: x + 8, y: 7))
          }.stroke(ws.ink.opacity(0.18), lineWidth: 1)
        }
      }
  }
}
