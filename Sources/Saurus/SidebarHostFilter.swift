import SwiftUI

enum SidebarHostFilter: Codable, Equatable {
  case all
  case online
  case only(Set<String>)

  @MainActor func includes(_ host: Host) -> Bool {
    switch self {
    case .all: return true
    case .online: return host.connected
    case .only(let ids): return ids.contains(host.id)
    }
  }
}

extension Workspace {
  var sidebarHosts: [Host] {
    if isQuick { return [host] }
    return hosts.filter { hostFilter.includes($0) }
  }

  func chooseHosts(_ choice: SidebarHostFilter) {
    if !choice.includes(host) { tabSelection = nil }
    hostFilter = choice
    hostPreferences.setSidebarFilter(choice)
  }

  func toggleHostVisibility(_ h: Host) {
    var ids = Set(sidebarHosts.map(\.id))
    if !ids.insert(h.id).inserted { ids.remove(h.id) }
    chooseHosts(ids.isEmpty || ids.count == hosts.count ? .all : .only(ids))
  }

  // Creating or restoring a tab can reveal a host in this window without
  // changing the user's default for future windows.
  func revealHost(_ h: Host) {
    if case .only(var ids) = hostFilter, ids.insert(h.id).inserted {
      hostFilter = .only(ids)
    }
  }
}

struct SidebarHostPicker: View {
  @ObservedObject var ws: Workspace
  @Binding var open: Bool

  private func preset(_ title: String, _ choice: SidebarHostFilter) -> some View {
    Button {
      ws.chooseHosts(choice)
      open = false
    } label: {
      HStack {
        Image(systemName: "checkmark").frame(width: 16).opacity(ws.hostFilter == choice ? 1 : 0)
        Text(title)
        Spacer()
      }.frame(height: 23).contentShape(Rectangle())
    }.accessibilityAddTraits(ws.hostFilter == choice ? .isSelected : [])
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Button {
        open = false
        ws.perform("client.sidebar.filter.focus")
      } label: {
        HStack {
          Image(systemName: "magnifyingglass").frame(width: 16)
          Text("Filter Tabs…")
          Spacer()
          if let key = ws.shortcuts.shortcuts["client.sidebar.filter.focus"]?.nonempty {
            Text(pretty(key)).foregroundStyle(.secondary)
          }
        }.frame(height: 23).contentShape(Rectangle())
      }
      Divider()
      preset("All Hosts", .all)
      preset("Online Hosts", .online)
      Divider()
      ScrollView {
        VStack(spacing: 2) {
          ForEach(ws.hosts) { h in
            HStack(spacing: 8) {
              Toggle(
                "Show " + h.label,
                isOn: Binding(
                  get: { ws.hostFilter.includes(h) },
                  set: { value in
                    if value != ws.hostFilter.includes(h) { ws.toggleHostVisibility(h) }
                  }
                )
              ).toggleStyle(.checkbox).labelsHidden().frame(width: 16)
              Button {
                ws.chooseHosts(.only([h.id]))
                open = false
              } label: {
                HStack {
                  Image(systemName: h === ws.local ? "laptopcomputer" : h.icon).frame(width: 18)
                  Text(h.label).lineLimit(1)
                  Spacer(minLength: 0)
                }.frame(height: 24).contentShape(Rectangle())
              }.help("Show only " + h.label)
            }
          }
        }
      }.frame(height: min(260, CGFloat(ws.hosts.count) * 26)).scrollBounceBehavior(.basedOnSize)
    }
    .buttonStyle(.plain).padding(12).frame(width: 238)
  }
}

struct SidebarFilterButton: View {
  @ObservedObject var ws: Workspace
  @State private var open = false

  var body: some View {
    Button {
      open.toggle()
    } label: {
      Image(systemName: "line.3.horizontal.decrease.circle")
        .symbolVariant(ws.hostFilter == .all ? .none : .fill)
        .font(.system(size: 15)).frame(width: 24, height: 24).contentShape(Rectangle())
    }.buttonStyle(.plain).help("Filter Hosts").accessibilityLabel("Filter Hosts")
      .popover(isPresented: $open, arrowEdge: .top) { SidebarHostPicker(ws: ws, open: $open) }
  }
}
