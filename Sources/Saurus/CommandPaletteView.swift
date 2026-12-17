import SwiftUI

struct CommandPaletteView: View {
  @ObservedObject var ws: Workspace
  let model: Palette
  private var query: String { ws.palette?.id == model.id ? ws.palette?.text ?? "" : model.text }
  private var searchText: Binding<String> {
    Binding(get: { query }, set: { value in
      guard ws.palette?.id == model.id else { return }
      ws.palette?.text = value
    })
  }
  @State private var selected: CommandResults.Row.ID?
  @State private var editing: Choice?
  @Environment(\.controlActiveState) private var activeState

  private var highlight: Color {
    ws.dark ? ws.themeAccent.mix(with: .black, by: 0.19) : ws.themeAccent
  }
  private var textColor: Color {
    ws.dark ? ws.ink.mix(with: .white, by: 0.74) : ws.ink
  }

  var body: some View {
    let results = CommandResults(ws, model: model, query: query)
    let rows = results.rows
    let defaultID = !model.editsShortcuts && query.isEmpty ? rows.first(where: \.current)?.id : nil
    let index = rows.firstIndex { $0.id == (selected ?? defaultID) } ?? 0
    let current = rows.isEmpty ? nil : rows[index]
    let keys = ws.shortcuts
    let routes = model.editsShortcuts ? [:] : ws.shortcutDestinations
    GeometryReader { geometry in
      let top = min(76, geometry.size.height * 0.13)
      let limit = min(500, geometry.size.height - top - 12)
      let bottom: CGFloat = model.editsShortcuts ? 35 : (results.pinned == nil ? 0 : 39)
      VStack(spacing: 0) {
        searchField(current, index: index, rows: rows)
        if rows.isEmpty {
          Text("No Results").foregroundStyle(ws.ink.opacity(0.56)).frame(height: results.listHeight)
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(spacing: 0) {
                ForEach(results.scrolling) { row in
                  VStack(spacing: 0) {
                    if let heading = row.heading {
                      Text(heading.rawValue).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ws.ink.opacity(0.56)).padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 28)
                        .padding(.top, 6).accessibilityAddTraits(.isHeader)
                    }
                    let key = row.isNewSession ? keys.paletteKey(for: "session.new") : row.choice.flatMap { keys.paletteKey(for: $0.id, routes: routes) }
                    result(row, selected: current?.id == row.id, shortcut: pretty(key ?? ""))
                  }.id(row.id)
                }
              }.padding(5)
            }
            .frame(height: min(results.listHeight, max(40, limit - 40 - bottom)))
            .accessibilityLabel("Commands")
            .onChange(of: current?.id, initial: true) { _, id in
              if let id, id != results.pinned?.id { proxy.scrollTo(id) }
            }
          }
        }
        if let create = results.pinned {
          separator
          result(create, selected: current?.id == create.id, shortcut: pretty(keys.paletteKey(for: "session.new") ?? ""))
            .padding(5)
        } else if model.editsShortcuts {
          separator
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
      }
      .font(.system(size: 13)).foregroundStyle(ws.ink)
      .frame(width: max(1, min(330, geometry.size.width - 20)))
      .background {
        RoundedRectangle(cornerRadius: 15).fill(ws.raisedSurface)
          .shadow(color: .black.opacity(activeState == .inactive ? 0 : 0.18), radius: 12, y: 5)
      }
      .background(ListCardAnchor(card: model.card))
      .padding(.top, top).frame(maxWidth: .infinity)
    }
    .onAppear { selected = model.commandSelection }
    .onChange(of: query) { _, _ in selected = nil }
    .onChange(of: ws.paletteStep) { before, after in
      move(after - before, from: index, rows: rows)
    }
    .onChange(of: ws.paletteConfirm) { _, _ in
      if ws.palette?.id == model.id { editing = current?.choice }
    }
    .sheet(item: $editing) { choice in
      ShortcutSheet(ws: ws, choice: choice, preferring: keys.displayKey(for: choice.id))
    }
  }

  private var separator: some View {
    Rectangle().fill(textColor.opacity(0.07)).frame(height: 1)
  }

  private func searchField(_ current: CommandResults.Row?, index: Int, rows: [CommandResults.Row]) -> some View {
    HStack(spacing: 6) {
      if let prefix = model.sessionPicker?.prefix ?? model.hostPicker?.prefix ?? model.settingPicker?.item.title {
        Text(prefix).font(.system(size: 12, weight: .medium)).foregroundStyle(textColor)
          .lineLimit(1).truncationMode(.tail).padding(.horizontal, 7).frame(height: 20)
          .frame(maxWidth: 185, alignment: .leading).fixedSize(horizontal: true, vertical: false)
          .background(ws.ink.opacity(0.17), in: RoundedRectangle(cornerRadius: 7))
      } else {
        Image(systemName: "magnifyingglass").foregroundStyle(textColor.opacity(0.6)).padding(.leading, 5)
      }
      SearchInput(
        text: searchText, placeholder: model.title, submit: { choose(current) },
        step: { move($0, from: index, rows: rows) },
        ink: NSColor(textColor), accent: NSColor(ws.themeAccent), fontSize: 13
      )
      .frame(minWidth: 35, maxWidth: .infinity, minHeight: 22, maxHeight: 22)
      .accessibilityLabel("Command Palette Search")
      if !query.isEmpty {
        Button { searchText.wrappedValue = "" } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(ws.ink.opacity(0.6))
        }.buttonStyle(.plain).accessibilityLabel("Clear")
      }
    }
    .padding(.leading, 5).padding(.trailing, 10).frame(height: 30)
    .background(textColor.opacity(ws.dark ? 0.11 : 0.07), in: RoundedRectangle(cornerRadius: 12))
    .padding(5)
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
    selected = rows[((index + delta) % rows.count + rows.count) % rows.count].id
  }

  private func choose(_ row: CommandResults.Row?) {
    guard let row, ws.palette?.id == model.id else { return }
    let filter = query
    ws.dismiss(cancel: false)
    row.open(in: ws, query: filter)
  }

  private func result(_ row: CommandResults.Row, selected: Bool, shortcut: String) -> some View {
    let color = selected ? highlight.legibleInk : textColor
    let preference = row.choice.flatMap { CommandResults.settings[$0.id] }
    let disclosure = preference.map { !$0.toggle }
      ?? (row.choice?.title.hasSuffix("…") == true || row.choice?.id == "session.rename"
        || row.choice?.id == "client.tab.rename" || row.choice?.id == "client.host.switch"
        || row.id == .moveTab)
    return Button { choose(row) } label: {
      HStack(spacing: 9) {
        if case .host = row.id, let host = row.host {
          Image(systemName: host.icon).frame(width: 20)
        }
        if let block = row.block {
          ProgramIcon(ws: ws, block: block, selected: row.current, focused: true, host: row.host)
            .frame(width: 20, height: 20).overlay(alignment: .topTrailing) {
              if row.unread { badge.offset(x: 1, y: -1) }
            }
        }
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 5) {
            marked(row.title, selected: selected || row.isNewSession)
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
        if preference?.id == TerminalSpacing.setting.id {
          Text(ws.terminalSpacing.label).font(.system(size: 12)).opacity(0.58)
        } else if let preference, !preference.options.isEmpty || preference.limits != nil {
          Text(preference.choiceTitle(ws.option(preference.id)))
            .font(.system(size: 12)).lineLimit(1).opacity(0.58).frame(maxWidth: 98, alignment: .trailing)
        }
        if !shortcut.isEmpty {
          Text(shortcut).font(.system(size: 12)).lineLimit(1)
            .opacity(selected ? 0.72 : 0.48)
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
    Circle().fill(ProgramIndicator.completionColor(dark: ws.dark)).frame(width: 7, height: 7)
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
