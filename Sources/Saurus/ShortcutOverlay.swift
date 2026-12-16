import SwiftUI

struct ShortcutOverlay: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    Group {
      if let message = ws.notice.nonempty ?? ws.local.configError.nonempty {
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
      } else if !ws.sequence.isEmpty
        && (ws.explicitHints || ws.enabled("terminal.keyboard.sequence_hints"))
      {
        let options = ws.shortcuts.hints(
          in: ws.sequence,
          actions: ws.local.config.object("actions").merging(ws.host.config.object("block_actions")) {
            local, _ in local
          })
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 5) {
            if !ws.sequence.mode.isEmpty { Text(ws.sequence.mode).foregroundStyle(.secondary) }
            ForEach(ws.sequence.keys.indices, id: \.self) { i in keycap(ws.sequence.keys[i]) }
            Spacer(minLength: 18)
            Text("Esc to cancel").foregroundStyle(.secondary).font(.system(size: 11))
          }
          if !options.isEmpty {
            Divider()
            let limit = min(
              options.count,
              max(4, Int(((ws.window?.contentView?.bounds.height ?? 440) - 128) / 28)))
            ForEach(0..<limit, id: \.self) { index in
              let (key, title) = options[index]
              HStack(spacing: 16) {
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                keycap(key)
              }
            }
            if options.count > limit {
              Text("+\(options.count-limit) more").foregroundStyle(.secondary)
            }
          }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(12)
        .frame(width: 260)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(
            .primary.opacity(0.12))
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
      } else if let mode = ws.modes.last?.0 {
        badge(mode)
      }
    }.padding(16)
  }
  func badge(_ message: String) -> some View {
    Text(message).font(.system(size: 12, weight: .medium)).padding(10)
      .background(.regularMaterial, in: Capsule())
  }
  func keycap(_ key: String) -> some View {
    Text(pretty(key)).font(.system(size: 12, weight: .medium, design: .rounded))
      .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 19)
      .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
  }
}
