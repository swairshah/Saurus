import SwiftUI

extension Workspace {
  func welcome() {
    for session in local.sessions {
      for tab in session.tabs {
        if let block = tab.blocks.first(where: { $0.onboarding }) {
          collapsed.remove(session.id)
          select(local, tab, block: block.id)
          return
        }
      }
    }
    host = local
    let block = ["flavor": "com.superlogical.onboarding.onboarding"]
    local.call(
      "session.create", ["label": "Welcome", "initial_windows": [["layout": ["block": block]]]]
    ) { [weak self] data in
      guard let self else { return }
      local.active = data.text("session_id")
      refresh()
    }
  }
}

struct Welcome: View {
  @ObservedObject var ws: Workspace
  let block: Block
  struct Page {
    let id, icon, name, detail, action, button: String
    init(
      _ id: String, _ icon: String, _ name: String, _ detail: String, _ action: String,
      _ button: String
    ) {
      self.id = id
      self.icon = icon
      self.name = name
      self.detail = detail
      self.action = action
      self.button = button
    }
  }
  let pages = [
    Page(
      "", "rectangle.split.2x1", "Welcome to Saurus",
      "Group tabs into sessions in the sidebar. Open a tab with ⌘T, split right with ⌘D or split down with ⇧⌘D. Find any command with ⇧⌘P.",
      "client.key_hints.show", "Keyboard Shortcuts"),
    Page(
      "appearance", "swatchpalette", "Choose a theme",
      "Use the command palette to try a theme. You can also change the font, cursor and layout in Settings (⌘,).",
      "client.theme.change", "Choose Theme…"),
    Page(
      "config", "curlybraces", "Bind your own commands",
      "Write actions in init.lua and add them to the command palette with rex.action. Use rex.bind to give an action a shortcut. Reload with ⌃⇧⌘R.",
      "config.edit", "Open Configuration File"),
    Page(
      "server", "desktopcomputer", "Keep sessions running",
      "Saurus Server keeps shells running when you quit this app. Open it again to pick up where you left off. You can connect to another Saurus server over SSH or Tailscale.",
      "client.pair_device", "Server Settings…"),
  ]
  var index: Int { pages.firstIndex { $0.id == block.step } ?? 0 }
  func go(_ i: Int) {
    if pages.indices.contains(i) {
      ws.host.call(
        "block.method", ["block_id": block.id, "method": "set_step", "args": ["step": pages[i].id]])
    } else if let t = ws.host.sessions.flatMap(\.tabs).first(where: {
      $0.blocks.contains(where: { !$0.onboarding })
    }) {
      ws.select(ws.host, t, block: t.blocks.first(where: { !$0.onboarding })?.id)
    } else {
      ws.newSession(ws.host, "home")
    }
  }
  var body: some View {
    let page = pages[index]
    VStack(spacing: 0) {
      HStack {
        Label("Welcome", systemImage: "hand.wave").font(.headline)
        Spacer()
        Button {
          ws.host.call("block.close", ["block_id": block.id, "undoable": true])
        } label: {
          Image(systemName: "xmark")
        }.buttonStyle(.plain).help("Close Pane").accessibilityLabel("Close Pane")
      }.padding(.horizontal, 12).frame(height: 34)
      GeometryReader { geo in
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            Image(systemName: page.icon).font(.system(size: 42, weight: .light)).foregroundStyle(
              .secondary)
            Text(page.name).font(.system(size: 28, weight: .semibold))
            Text(page.detail).font(.system(size: 15)).foregroundStyle(.secondary).lineSpacing(4)
              .fixedSize(horizontal: false, vertical: true)
            Button(page.button) { ws.perform(page.action) }
            Divider().padding(.top, 18)
            HStack {
              ForEach(pages.indices, id: \.self) { i in
                Button {
                  go(i)
                } label: {
                  Circle().fill(ws.ink.opacity(i == index ? 0.9 : 0.23)).frame(width: 7, height: 7)
                    .padding(.vertical, 6)
                }.buttonStyle(.plain).accessibilityLabel(pages[i].name)
              }
              Spacer()
              if index > 0 { Button("Back") { go(index - 1) } }
              Button(index == pages.count - 1 ? "Open Terminal" : "Continue") { go(index + 1) }
                .buttonStyle(.borderedProminent)
            }
          }.controlSize(.large).frame(maxWidth: 424).padding(32).frame(
            maxWidth: .infinity, minHeight: geo.size.height)
        }
      }
    }.background(ws.background, in: RoundedRectangle(cornerRadius: 10)).overlay(
      RoundedRectangle(cornerRadius: 10).stroke(ws.ink.opacity(0.14))
    )
    .foregroundStyle(ws.ink)
  }
}
