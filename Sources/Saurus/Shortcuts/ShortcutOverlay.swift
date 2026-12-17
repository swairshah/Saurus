import SwiftUI

struct ShortcutOverlay: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    let message = ws.notice.nonempty ?? ws.local.configError.nonempty
    let control = ws.showsKeyHints || message != nil ? nil : ws.controlNotice
    return Group {
      if ws.showsKeyHints {
        hints
      } else if let message {
        if let link = ws.noticeLink {
          HStack(spacing: 12) {
            Text(message).lineLimit(1).truncationMode(.middle)
            Button("Copy Link") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(link.absoluteString, forType: .string)
              ws.show("Link copied")
            }.buttonStyle(.plain).foregroundStyle(ws.themeAccent).fixedSize()
          }
          .font(.system(size: 12, weight: .medium))
          .padding(.horizontal, 14).padding(.vertical, 10)
          .background(.regularMaterial, in: Capsule())
        } else {
          badge(message)
        }
      } else if let control {
        Text(verbatim: control)
          .font(.system(size: 12))
          .lineLimit(1).truncationMode(.middle).foregroundStyle(ws.ink)
          .padding(.horizontal, 12).frame(height: 30)
          .background(ws.raisedSurface, in: Capsule())
          .overlay(Capsule().strokeBorder(ws.ink.opacity(0.16), lineWidth: 0.6))
          .allowsHitTesting(false)
      } else if let mode = ws.modes.last?.0 {
        badge(mode)
      }
    }.padding(control == nil ? 16 : ws.compactPanes ? 9 : 26)
  }
  var choices: [(String, String)] {
    var actions = ws.local.config.object("actions").merging(ws.host.config.object("block_actions")) {
      local, _ in local
    }
    if ws.host !== ws.local {
      for (name, metadata) in ws.host.config.object("actions") {
        actions["host:\(ws.host.id):\(name)"] = metadata
      }
    }
    if ws.sequence.mode.isEmpty {
      for (name, route) in ws.shortcutDestinations {
        let title = actions.object(route).text("title").nonempty ?? name
        let suffix = ws.remoteAction(route) == nil ? "Unavailable" : ws.host.label
        actions[name] = ["title": title + " · " + suffix]
      }
    }
    return ws.shortcuts.hints(in: ws.sequence, actions: actions)
  }

  private var hints: some View {
    let options = choices
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 5) {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 5) {
            if !ws.sequence.mode.isEmpty { Text(ws.sequence.mode).foregroundStyle(.secondary) }
            ForEach(ws.sequence.keys.indices, id: \.self) { i in keycap(ws.sequence.keys[i]) }
          }.fixedSize()
          Text(pretty(ws.sequence.chord)).lineLimit(1).truncationMode(.head)
        }
        Spacer(minLength: 4)
        Text("Esc to cancel").foregroundStyle(.secondary).font(.system(size: 11)).fixedSize()
      }
      if !options.isEmpty {
        Divider()
        // Use the space offered by the actual window, including small
        // Quick Terminals. Keep the prefix visible as the list scrolls.
        ViewThatFits(in: .vertical) {
          rows(options).fixedSize(horizontal: false, vertical: true)
          ScrollView(.vertical) { rows(options).padding(.trailing, 10) }
            .scrollIndicatorsFlash(onAppear: true)
            .focusable(false)
            .id(ws.sequence)
        }
      }
    }
    .font(.system(size: 12, weight: .medium))
    .padding(12)
    .frame(width: 260)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12))
    )
    .background(ListCardAnchor(card: ws.keyHintsCard).allowsHitTesting(false))
    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
  }

  private func rows(_ options: [(String, String)]) -> some View {
    VStack(spacing: 8) {
      ForEach(options.indices, id: \.self) { index in
        let (key, title) = options[index]
        HStack(spacing: 12) {
          Text(title).lineLimit(1).help(title)
          Spacer(minLength: 0)
          keycap(key).layoutPriority(1)
        }
      }
    }
  }

  func badge(_ message: String) -> some View {
    Text(message).font(.system(size: 12, weight: .medium)).padding(10)
      .background(.regularMaterial, in: Capsule())
  }
  func keycap(_ key: String) -> some View {
    Text(pretty(key)).font(.system(size: 12, weight: .medium, design: .rounded)).lineLimit(1)
      .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 19)
      .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
  }
}
