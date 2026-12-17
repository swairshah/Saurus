import SwiftUI

// Status is reported by panes. A split tab can have several programs that
// need attention, including one behind the currently focused terminal.
struct ProgramActivity {
  struct Item: Identifiable {
    let id: PaneAddress
    let host: Host
    let sessionID, sessionName: String
    let tab: Tab
    let pane: Block
    let state: String
    let unread: Bool
    let display: TerminalTitle
    var title: String { display.name.nonempty ?? tab.name }
    var completedAt: Date? { state == "done" ? pane.statusUpdatedAt : nil }
    @MainActor var context: String { host.label + " · " + sessionName }
    var detail: String {
      pane.message.nonempty ?? display.path.nonempty ?? tab.label.nonempty ?? state.capitalized
    }
  }
  struct Section: Identifiable {
    let id, title: String
    var items: [Item]
  }

  let sections: [Section]
  let items: [Item]

  static func age(since date: Date, at now: Date) -> String {
    let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
    switch minutes {
    case 0: return "now"
    case 1..<60: return "\(minutes)m"
    case 60..<1440: return "\(minutes / 60)h"
    default: return "\(minutes / 1440)d"
    }
  }

  @MainActor init(_ ws: Workspace, query: String, includeMatches: Bool = false) {
    var sessions = [Section]()
    let showIdle = ws.enabled("notifications.activity.idle_in_activity")
    let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
    for host in ws.sidebarHosts where host.connected {
      for session in ws.sidebarSessions(on: host) {
        var rows = [Item]()
        for tab in session.tabs {
          for pane in tab.blocks where !host.closingBlocks.contains(pane.id) {
            let unread =
              ws.paneUnread(host, pane)
              || (ws.unread.contains(tab.id) && pane.id == tab.focused?.id)
            let state: String
            if ws.statusEnabled(pane.state) {
              state = pane.state
            } else if unread {
              state = "unread"
            } else if pane.state == "idle" && showIdle {
              state = "idle"
            } else if includeMatches && !terms.isEmpty {
              state = "tabs"
            } else {
              continue
            }
            let display = tab.blocks.count == 1 ? ws.displayTitle(tab) : ws.displayTitle(pane)
            if !terms.isEmpty {
              let searchable = [
                host.label, session.label, tab.label, display.name, pane.program,
                pane.title, pane.message, display.path, pane.cwd, state,
              ].joined(separator: " ")
              guard terms.allSatisfy({ searchable.localizedCaseInsensitiveContains($0) }) else {
                continue
              }
            }
            rows.append(
              Item(
                id: PaneAddress(host: host.id, block: pane.id), host: host, sessionID: session.id,
                sessionName: session.label, tab: tab, pane: pane, state: state, unread: unread,
                display: display))
          }
        }
        if !rows.isEmpty {
          sessions.append(
            Section(
              id: host.id + "/" + session.id,
              title: host.label + " · " + session.label, items: rows))
        }
      }
    }
    if ws.activityPriority {
      let grouped = Dictionary(grouping: sessions.flatMap(\.items), by: \.state)
      sections = ["blocked", "error", "unread", "done", "working", "idle", "tabs"].compactMap {
        state in
        guard var rows = grouped[state] else { return nil }
        if state == "done" {
          // Older servers omit the timestamp. Preserve their relative order.
          rows.sort { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
        }
        return Section(id: state, title: state == "error" ? "Failed" : state.capitalized, items: rows)
      }
    } else {
      sections = sessions
    }
    items = sections.flatMap(\.items)
  }
}

extension Workspace {
  func visitActivity(_ item: ProgramActivity.Item) {
    let h = item.host
    guard hosts.contains(where: { $0 === h }), h.connected, h.hasPane(item.pane.id),
      let live = sidebarSessions(on: h).flatMap(\.tabs).first(where: { tab in
        tab.blocks.contains { $0.id == item.pane.id }
      })
    else { return }
    select(h, live, block: item.pane.id)
  }

  func closeActivity(_ item: ProgramActivity.Item, wholeTab: Bool = false) {
    let h = item.host
    guard h.connected, h.hasPane(item.pane.id),
      let current = h.sessions.flatMap(\.tabs).first(where: { $0.id == item.tab.id }),
      current.blocks.contains(where: { $0.id == item.pane.id })
    else { return }
    if wholeTab || current.blocks.count == 1 {
      closeItem(h, tab: current.id)
    } else {
      closeItem(h, pane: item.pane.id)
    }
  }
}

struct ActivityRow: View {
  @ObservedObject var ws: Workspace
  let item: ProgramActivity.Item
  var popup = false
  var highlighted = false
  let open: () -> Void
  @State private var hover = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var current: Bool { ws.host === item.host && ws.block?.id == item.pane.id }
  private var split: Bool { item.tab.blocks.count > 1 }
  private var size: CGFloat { popup ? 13.5 : ws.sidebarGrid.font }

  private var priorityRow: Bool { !popup && ws.activityPriority }
  var contents: some View {
    VStack(alignment: .leading, spacing: 5) {
      headline
      if priorityRow, item.state != "done", let message = item.pane.message.nonempty {
        if item.pane.needsAttention {
          let tint: Color = item.state == "error" ? .red : .orange
          Text(verbatim: message)
            .font(.system(size: size - 1)).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(tint.opacity(ws.dark ? 0.16 : 0.1), in: RoundedRectangle(cornerRadius: 7))
        } else if item.state == "working" {
          ActivityMessage(
            text: message,
            animate: !reduceMotion && ws.option("interface.animation.style") != "off"
              && !ws.isMuted(item.tab.id, on: item.host)
          )
          .font(.system(size: size - 2)).foregroundStyle(ws.ink.opacity(0.82))
          .padding(.horizontal, 8).padding(.vertical, 3)
          .background(ws.ink.opacity(0.07), in: Capsule())
        } else {
          Text(verbatim: message).font(.system(size: size - 2))
            .lineLimit(2).foregroundStyle(ws.ink.opacity(0.75))
        }
      }
    }
    .padding(.horizontal, 9).padding(.vertical, 6)
    .foregroundStyle(ws.ink)
    .background(
      (popup ? highlighted : current) ? ws.raisedSurface : ws.ink.opacity(hover ? 0.06 : 0),
      in: RoundedRectangle(cornerRadius: 10, style: .continuous)
    )
  }

  private var headline: some View {
    HStack(spacing: 7) {
      ProgramIcon(ws: ws, block: item.pane, selected: current, focused: current, host: item.host)
        .scaleEffect(size / 13)
        .modifier(AttentionBounce(
          enabled: !popup && ws.animatedAttention(item.pane, on: item.host, reduceMotion: reduceMotion),
          scale: size / 13))
        .frame(width: 20 * size / 13, height: 22 * size / 13)
        .overlay(alignment: .topTrailing) {
          if item.unread {
            let reason = ws.unreadPanes[item.id] ?? .manual
            ProgramIndicator(reason: reason, dark: ws.dark, background: ws.chrome, scale: size / 13)
          }
        }
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: item.title).font(.system(size: size)).lineLimit(1)
          .foregroundStyle(ws.ink.opacity(priorityRow && !current && !hover ? 0.74 : 1))
        HStack(spacing: 5) {
          Text(verbatim: priorityRow ? item.sessionName : item.detail)
            .lineLimit(popup || priorityRow ? 1 : 2)
            .foregroundStyle(ws.ink.opacity(priorityRow ? 0.52 : 0.65))
          if priorityRow, !hover, let updated = item.completedAt {
            Spacer(minLength: 0)
            TimelineView(.periodic(from: updated, by: 60)) { clock in
              Text(ProgramActivity.age(since: updated, at: clock.date))
                .foregroundStyle(ws.ink.opacity(0.44)).fixedSize()
            }.help(updated.formatted())
          }
        }.font(.system(size: size - 2))
      }.frame(maxWidth: .infinity, alignment: .leading)
      if popup && ws.activityPriority {
        Text(item.context).font(.caption).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(ws.ink.opacity(0.55)).frame(maxWidth: 138, alignment: .trailing)
      }
      if hover && !popup {
        Button {
          ws.closeActivity(item)
        } label: {
          Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            .frame(width: 16, height: 22).contentShape(Rectangle())
        }.buttonStyle(.plain).help(split ? "Close Pane" : "Close Tab")
      } else if ws.isMuted(item.tab.id, on: item.host) {
        Image(systemName: "speaker.slash.fill").font(.caption2).foregroundStyle(.secondary)
      } else if item.state != "unread" && item.state != "tabs" {
        Status(block: item.pane)
      }
    }
  }
  var body: some View {
    contents.contentShape(Rectangle()).onTapGesture(perform: open).onHover { hover = $0 }
      .overlay { if !popup { ActivityMiddleClick { ws.closeActivity(item) } } }
      .closeAnchor(
        ws, item.host, split ? .pane(item.pane.id) : .tab(item.tab.id),
        edge: popup ? .bottom : (ws.sidebarOnRight ? .leading : .trailing))
      .help(item.context + " · " + item.title + "\n" + item.detail)
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
      .accessibilityAction { open() }
      .contextMenu { commands }
  }
  @ViewBuilder private var commands: some View {
    Button("Open", action: open)
    Button(item.unread ? "Mark as Read" : "Mark as Unread") {
      if item.unread && ws.unread.contains(item.tab.id) {
        ws.unread.remove(item.tab.id)
      }
      ws.markPane(item.host, item.pane.id, unread: !item.unread)
    }
    Button(ws.isMuted(item.tab.id, on: item.host) ? "Unmute Tab" : "Mute Tab") {
      ws.muteTabs([item.tab.id], on: item.host, muted: !ws.isMuted(item.tab.id, on: item.host))
    }
    Divider()
    if split { Button("Close Pane") { ws.closeActivity(item) } }
    Button("Close Tab") { ws.closeActivity(item, wholeTab: true) }
  }
}

private struct ActivityMiddleClick: NSViewRepresentable {
  let close: () -> Void
  final class Target: NSView {
    var close: (() -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent, event.type == .otherMouseDown, event.buttonNumber == 2
      else { return nil }
      return super.hitTest(point)
    }
    override func otherMouseDown(with event: NSEvent) {
      if event.buttonNumber == 2 { close?() }
    }
  }
  func makeNSView(context: Context) -> Target { Target() }
  func updateNSView(_ view: Target, context: Context) { view.close = close }
}
