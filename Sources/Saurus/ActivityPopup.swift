import SwiftUI

struct ActivityPopupState: Equatable {
  var query = ""
  var selection: PaneAddress?

  func highlighted(in list: ProgramActivity) -> ProgramActivity.Item? {
    if let selection, let item = list.items.first(where: { $0.id == selection }) { return item }
    return list.items.first
  }
}

extension Workspace {
  var showsActivity: Bool { activityPopup != nil || (activity && sidebar) }

  func showActivity(priority: Bool? = nil) {
    if let priority { activityPriority = priority }
    if horizontal || isQuick {
      showActivityPopup()
    } else {
      sidebar = true
      activity = true
    }
  }

  func toggleActivity() {
    if activityPopup != nil {
      dismissActivityPopup()
    } else if activity && sidebar {
      activity = false
    } else {
      showActivity()
    }
  }

  func focusTabFilter() {
    if horizontal || isQuick {
      showActivityPopup()
    } else {
      sidebar = true
      filtering = true
      filterFocusRequest &+= 1
    }
  }

  func endTabFilter() {
    filtering = false
    filter = ""
    focus()
  }

  private func showActivityPopup() {
    guard palette == nil else { return }
    endSequence()
    tabSelection = nil
    if activityPopup == nil { activityPopup = ActivityPopupState() }
    filterFocusRequest &+= 1
  }

  func dismissActivityPopup() {
    activityPopup = nil
    focus()
  }

  func filterActivity(_ query: String) {
    guard let state = activityPopup, query != state.query else { return }
    activityPopup = ActivityPopupState(query: query)
  }

  func stepActivity(_ delta: Int) {
    guard let state = activityPopup else { return }
    let list = ProgramActivity(self, query: state.query, includeMatches: true)
    guard !list.items.isEmpty else { return }
    let index = list.items.firstIndex { $0.id == state.selection } ?? 0
    let next = (index + delta + list.items.count) % list.items.count
    activityPopup?.selection = list.items[next].id
  }

  func submitActivity() {
    guard let state = activityPopup else { return }
    let list = ProgramActivity(self, query: state.query, includeMatches: true)
    if let item = state.highlighted(in: list) { openActivity(item) }
  }

  func openActivity(_ item: ProgramActivity.Item) {
    dismissActivityPopup()
    visitActivity(item)
  }

  func handleActivityKey(_ key: String, physical: String) -> Bool {
    switch key {
    case "up", "shift+tab", "ctrl+k", "ctrl+p": stepActivity(-1)
    case "down", "tab", "ctrl+j", "ctrl+n": stepActivity(1)
    case "escape": dismissActivityPopup()
    case "enter": submitActivity()
    default:
      let action: String?
      switch shortcuts.resolve(key, physical: physical, modes: [], sequence: ShortcutSequence()) {
      case .run(let binding, _): action = binding.action
      case .pass: action = ShortcutBindings.defaultCommand(key)
      default: action = nil
      }
      switch action {
      case "client.tab.next", "client.list.next": stepActivity(1)
      case "client.tab.previous", "client.list.previous": stepActivity(-1)
      case "client.sidebar.activity.toggle": dismissActivityPopup()
      case "client.sidebar.filter.focus": focusTabFilter()
      default: return false
      }
    }
    return true
  }
}

struct ActivityPopup: View {
  @ObservedObject var ws: Workspace

  var body: some View {
    if let state = ws.activityPopup {
      let list = ProgramActivity(ws, query: state.query, includeMatches: true)
      let highlight = state.highlighted(in: list)?.id
      ZStack(alignment: .top) {
        Button { ws.dismissActivityPopup() } label: {
          Color.black.opacity(0.18).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Dismiss Activity")
        VStack(spacing: 0) {
          HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16))
            SearchInput(
              text: Binding(get: { ws.activityPopup?.query ?? "" }, set: ws.filterActivity),
              placeholder: "Filter Activity and Tabs", submit: ws.submitActivity,
              step: ws.stepActivity, ink: NSColor(ws.ink), accent: NSColor(ws.themeAccent)
            )
            .id(ws.filterFocusRequest).frame(height: 25)
            if !state.query.isEmpty {
              IconButton("xmark.circle.fill", "Clear Filter") { ws.filterActivity("") }
            }
            Menu {
              Button("Group by Priority") { ws.activityPriority = true }
              Button("Group by Session") { ws.activityPriority = false }
              Divider()
              if let option = preferences.first(where: {
                $0.id == "notifications.activity.idle_in_activity"
              }) {
                Toggle(
                  "Show Idle Processes",
                  isOn: Binding(
                    get: { ws.enabled(option.id) },
                    set: { ws.setPreference(option, String($0)) }))
              }
            } label: {
              Image(systemName: "ellipsis.circle").font(.system(size: 16))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
              .accessibilityLabel("Activity Options")
          }.padding(.horizontal, 18).frame(height: 52)
          Divider()
          if list.items.isEmpty {
            Text(state.query.isEmpty ? "No activity" : "No matching tabs")
              .foregroundStyle(ws.ink.opacity(0.65)).frame(height: 74)
          } else {
            ScrollViewReader { proxy in
              ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                  ForEach(list.sections) { section in
                    Text(section.title).font(.system(size: 12, weight: .semibold))
                      .foregroundStyle(ws.ink.opacity(0.6)).frame(height: 26)
                      .padding(.leading, 9)
                    ForEach(section.items) { item in
                      ActivityRow(
                        ws: ws, item: item, popup: true, highlighted: item.id == highlight
                      ) {
                        ws.openActivity(item)
                      }.id(item.id)
                    }
                  }
                }.padding(8)
              }.frame(
                maxHeight: min(380, CGFloat(list.sections.count * 28 + list.items.count * 49 + 16))
              )
              .onChange(of: highlight) { _, value in
                if let value { proxy.scrollTo(value) }
              }
            }
          }
        }
        .foregroundStyle(ws.ink)
        .frame(maxWidth: 550)
        .background {
          RoundedRectangle(cornerRadius: 17).fill(ws.tabStrip)
            .shadow(color: .black.opacity(0.24), radius: 30, y: 9)
        }
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(ws.tabStroke, lineWidth: 0.8))
        .padding(.horizontal, 24).padding(.top, ws.isQuick ? 12 : 58).padding(.bottom, 12)
        .accessibilityElement(children: .contain).accessibilityLabel("Activity")
      }
    }
  }
}
