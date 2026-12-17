import SwiftUI

struct CommandPaletteView: View {
  @ObservedObject var ws: Workspace
  let model: Palette
  @State private var query = ""
  @State private var selected: CommandResults.Row.ID?
  @State private var editing: Choice?

  private var highlight: Color {
    ws.dark ? ws.themeAccent.mix(with: .black, by: 0.19) : ws.themeAccent
  }
  private var textColor: Color {
    ws.dark ? ws.ink.mix(with: .white, by: 0.74) : ws.ink
  }

  var body: some View {
    let results = CommandResults(ws, model: model, query: query)
    let rows = results.rows
    let index = rows.firstIndex { $0.id == selected } ?? 0
    let current = rows.isEmpty ? nil : rows[index]
    let keys = ws.shortcuts.shortcuts
    GeometryReader { geometry in
      let top = min(76, geometry.size.height * 0.13)
      let limit = min(500, geometry.size.height - top - 12)
      VStack(spacing: 0) {
        HStack(spacing: 7) {
          Image(systemName: "magnifyingglass").foregroundStyle(ws.ink.opacity(0.7))
          SearchInput(
            text: $query, placeholder: model.title, submit: { choose(current) },
            step: { move($0, from: index, rows: rows) },
            ink: NSColor(textColor), accent: NSColor(ws.themeAccent), fontSize: 13
          )
          .frame(height: 22)
          if !query.isEmpty {
            Button { query = "" } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(ws.ink.opacity(0.6))
            }.buttonStyle(.plain).accessibilityLabel("Clear")
          }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(ws.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .padding(5)
        if rows.isEmpty {
          Text("No Results").foregroundStyle(ws.ink.opacity(0.56)).frame(height: 52)
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                  VStack(spacing: 0) {
                    if let heading = row.heading {
                      Text(heading.rawValue).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ws.ink.opacity(0.56)).padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 28)
                        .padding(.top, 6).accessibilityAddTraits(.isHeader)
                    }
                    let key = row.choice.flatMap { keys[$0.id] } ?? ""
                    result(row, selected: current?.id == row.id, shortcut: pretty(key))
                  }.id(row.id)
                }
              }.padding(5)
            }
            .frame(height: min(results.listHeight, max(40, limit - 75)))
            .accessibilityLabel("Commands")
            .onChange(of: selected) { _, id in
              if let id { proxy.scrollTo(id) }
            }
            .onChange(of: query) { _, _ in
              selected = nil
              if let first = rows.first { proxy.scrollTo(first.id, anchor: .top) }
            }
          }
        }
        Divider()
        HStack(spacing: 16) {
          Spacer(minLength: 0)
          Button { editing = current?.choice } label: {
            hint("Change Keybinding", "⌘↩")
          }.disabled(current?.choice == nil)
          Button { choose(current) } label: {
            hint("Action", "↩")
          }.disabled(current == nil)
        }.padding(.horizontal, 15).frame(height: 34)
          .buttonStyle(.plain).foregroundStyle(ws.ink.opacity(0.64))
      }
      .font(.system(size: 13)).foregroundStyle(ws.ink)
      .frame(width: max(1, min(330, geometry.size.width - 20)))
      .background {
        RoundedRectangle(cornerRadius: 15).fill(ws.raisedSurface)
          .shadow(color: .black.opacity(0.36), radius: 12, y: 5)
      }
      .background(ListCardAnchor(card: model.card))
      .overlay(RoundedRectangle(cornerRadius: 15).stroke(ws.ink.opacity(0.13), lineWidth: 0.8))
      .padding(.top, top).frame(maxWidth: .infinity)
    }
    .onAppear { query = model.text }
    .onChange(of: ws.paletteStep) { before, after in
      move(after - before, from: index, rows: rows)
    }
    .onChange(of: ws.paletteConfirm) { _, _ in
      if ws.palette?.id == model.id { editing = current?.choice }
    }
    .sheet(item: $editing) { choice in ShortcutSheet(ws: ws, choice: choice) }
  }

  private func hint(_ title: String, _ key: String) -> some View {
    HStack(spacing: 6) {
      Text(title)
      Text(key).padding(.horizontal, 4).frame(height: 17)
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(ws.ink.opacity(0.18)))
    }.font(.system(size: 11))
  }

  private func move(_ delta: Int, from index: Int, rows: [CommandResults.Row]) {
    guard !rows.isEmpty else { return }
    selected = rows[min(rows.count - 1, max(0, index + delta))].id
  }

  private func choose(_ row: CommandResults.Row?) {
    guard let row, ws.palette?.id == model.id else { return }
    ws.dismiss(cancel: false)
    row.open(in: ws)
  }

  private func result(_ row: CommandResults.Row, selected: Bool, shortcut: String) -> some View {
    let color = selected ? highlight.legibleInk : textColor
    let preference = row.choice.flatMap { item in preferences.first { $0.action == item.id } }
    let disclosure = preference.map { !$0.toggle }
      ?? (row.choice?.title.hasSuffix("…") == true || row.choice?.id == "session.rename"
        || row.choice?.id == "client.tab.rename" || row.choice?.id == "client.host.switch")
    return Button { choose(row) } label: {
      HStack(spacing: 9) {
        if let block = row.block {
          ProgramIcon(ws: ws, block: block, selected: row.current, focused: true, host: row.host)
            .frame(width: 20, height: 20).overlay(alignment: .topTrailing) {
              if row.unread { badge.offset(x: 1, y: -1) }
            }
        }
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 5) {
            marked(row.title, selected: selected)
              .font(.system(size: 13))
            if row.unread && row.block == nil { badge }
          }
          if row.block != nil {
            marked(row.subtitle, selected: selected, size: 11).font(.system(size: 11)).opacity(0.75)
          }
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if row.block == nil && !row.subtitle.isEmpty {
          Text(row.subtitle).font(.caption).lineLimit(1).opacity(0.67)
        }
        if let preference, !preference.options.isEmpty {
          Text(preference.choiceTitle(ws.option(preference.id)))
            .font(.system(size: 12)).lineLimit(1).opacity(0.58).frame(maxWidth: 98, alignment: .trailing)
        }
        if !shortcut.isEmpty {
          Text(shortcut).font(.system(size: 12, weight: .medium)).lineLimit(1).opacity(0.72)
        }
        if row.current || disclosure {
          Image(systemName: row.current ? "checkmark" : "chevron.right")
            .font(.system(size: 10, weight: .semibold)).opacity(selected ? 0.95 : 0.55)
        }
      }
      .foregroundStyle(color).padding(.horizontal, 10)
      .frame(height: row.height).contentShape(Rectangle())
      .background(selected ? highlight : .clear, in: RoundedRectangle(cornerRadius: 11))
    }
    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    .contextMenu {
      if let command = row.choice {
        Button("Change Keybinding…") { editing = command }
      }
    }
  }

  private var badge: some View {
    Circle().fill(Color(terminalHex: ws.dark ? "91a7bd" : "669ad1")).frame(width: 7, height: 7)
      .overlay(Circle().stroke(ws.raisedSurface, lineWidth: 1))
  }

  private func marked(_ text: String, selected: Bool, size: CGFloat = 13) -> Text {
    guard !selected, !query.isEmpty else { return Text(verbatim: text) }
    var label = AttributedString(text)
    for term in query.split(whereSeparator: \.isWhitespace) {
      if let range = label.range(of: String(term), options: [.caseInsensitive, .diacriticInsensitive]) {
        label[range].foregroundColor = ws.themeAccent
        label[range].font = .system(size: size, weight: .semibold)
      }
    }
    return Text(label)
  }
}
