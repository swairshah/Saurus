import SwiftUI

// A selection controls visibility. Only an explicit Disconnect moves a host
// into the closed group. Failed connections stay in place for a retry.
struct SidebarHosts {
  struct Section: Identifiable {
    let host: Host
    let sessions: [Session]
    var id: String { host.id }
  }

  var sections = [Section]()
  var disconnected = [Host]()
  var emptyMessage = ""

  @MainActor init(_ ws: Workspace) {
    let hosts = ws.sidebarHosts
    let paused = ws.hostPreferences.paused
    let showIdle = ws.enabled("notifications.activity.idle_in_activity")
    for host in hosts {
      if paused.contains(host.id) {
        if !ws.activity && ws.filter.isEmpty { disconnected.append(host) }
        continue
      }
      var sessions = host.connected ? ws.sidebarSessions(on: host) : []
      if ws.activity || !ws.filter.isEmpty {
        sessions = sessions.compactMap { session in
          var section = session
          section.tabs = session.tabs.filter { tab in
            if ws.activity {
              guard let state = tab.alert?.state, state != "idle" || showIdle else { return false }
            }
            return ws.filter.isEmpty
              || (session.label + " " + tab.name + " " + tab.path)
                .localizedCaseInsensitiveContains(ws.filter)
          }
          return section.tabs.isEmpty ? nil : section
        }
        if sessions.isEmpty { continue }
      }
      sections.append(Section(host: host, sessions: sessions))
    }
    guard sections.isEmpty && disconnected.isEmpty else { return }
    if hosts.isEmpty {
      emptyMessage = ws.hostFilter == .online ? "No online hosts" : "No matching hosts"
    } else {
      emptyMessage = !ws.filter.isEmpty ? "No matching tabs" : "No activity"
    }
  }
}

extension Sidebar {
  @ViewBuilder func hostList(_ list: SidebarHosts) -> some View {
    if !list.emptyMessage.isEmpty {
      VStack(spacing: 8) {
        Text(list.emptyMessage).font(.callout).foregroundStyle(ws.ink.opacity(0.65))
        if ws.sidebarHosts.isEmpty {
          Button("Show All Hosts") { ws.chooseHosts(.all) }
        } else if !ws.filter.isEmpty {
          Button("Clear Filter") { ws.filter = "" }
        }
      }.frame(maxWidth: .infinity).padding(.top, 15)
    }
    ForEach(list.sections) { section in
      if ws.activity && ws.activityPriority {
        priorities(section.host, sessions: section.sessions)
      } else {
        hostSection(section.host, sessions: section.sessions)
      }
    }
    if !list.disconnected.isEmpty {
      Button {
        showDisconnected.toggle()
      } label: {
        HStack(spacing: 4) {
          Text("Disconnected").font(.system(size: ws.sidebarGrid.font - 1, weight: .semibold))
          Spacer(minLength: 0)
          Image(systemName: showDisconnected ? "chevron.down" : "chevron.right")
            .font(.system(size: 10, weight: .bold))
        }.foregroundStyle(ws.ink.opacity(0.6)).padding(.horizontal, 10)
          .frame(height: ws.sidebarGrid.host).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityValue(showDisconnected ? "Expanded" : "Collapsed")
      if showDisconnected {
        ForEach(list.disconnected) { h in
          HStack(spacing: 5) {
            Image(systemName: h.icon)
            Text(h.label).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Button("Connect") { ws.reconnectHost(h) }.controlSize(.small)
              .accessibilityLabel("Connect to " + h.label)
          }
          .font(.system(size: ws.sidebarGrid.font - 1)).padding(.horizontal, 6)
          .frame(height: ws.sidebarGrid.row).help(h.label)
          .contextMenu { hostCommands(h) }
        }
      }
    }
  }

  @ViewBuilder func hostCommands(_ h: Host) -> some View {
    Button("New Session") { ws.newSession(h) }.disabled(!h.connected)
    if h !== ws.local {
      HostMenuItems(ws: ws, host: h) {
        ws.hostEditor = HostDraft(
          h.record, sourceHome: h.homeToken.isEmpty ? "" : ws.homeList.endpoint)
      }
    } else if !h.connected && h.bridge == nil {
      Button("Reconnect") { ws.reconnectHost(h) }
    }
  }

  @ViewBuilder func hostStatus(_ h: Host, empty: Bool) -> some View {
    if !h.connected {
      VStack(alignment: .leading, spacing: 5) {
        Text(h.status).font(.caption).foregroundStyle(ws.ink.opacity(0.68))
          .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(h.status)
        if h.bridge == nil {
          let pending = !ws.hostPreferences.accepted(h.homeToken)
          Button(pending || h.status == "Stopped" ? "Connect" : "Retry") { ws.reconnectHost(h) }
            .controlSize(.small)
        }
      }.padding(.horizontal, 10).padding(.bottom, 6)
    } else if empty {
      Button {
        ws.newSession(h)
      } label: {
        Label("New Session", systemImage: "plus.circle")
          .font(.system(size: ws.sidebarGrid.font, weight: .medium))
          .padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: ws.sidebarGrid.row).contentShape(Rectangle())
      }.buttonStyle(.plain).foregroundStyle(ws.ink.opacity(0.72))
    }
  }
}
