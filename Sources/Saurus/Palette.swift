import GhosttyTheme
import SwiftUI

struct PaletteView: View {
  @ObservedObject var ws: Workspace
  let model: Palette
  @State var text = ""
  @State var selected = 0
  @State var checked = Set<String>()
  var filtered: [Choice] {
    let q = text.lowercased().split(separator: " ")
    if q.isEmpty { return model.choices }
    let results = model.choices.filter { item in
      let haystack = (item.title + " " + item.detail + " " + item.keywords).lowercased()
      return q.allSatisfy { haystack.contains($0) }
    }
    let needle = q.joined(separator: " ")
    return results.sorted { lhs, rhs in
      func rank(_ title: String) -> Int {
        let name = title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        return name == needle ? 0 : name.hasPrefix(needle) ? 1 : name.contains(needle) ? 2 : 3
      }
      return rank(lhs.title) < rank(rhs.title)
    }
  }
  var body: some View {
    ZStack(alignment: .top) {
      Color.black.opacity(0.22).contentShape(Rectangle()).onTapGesture { ws.dismiss() }
      VStack(spacing: 0) {
        if !model.placeholder.isEmpty {
          Text(model.title).font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 12)
        }
        HStack(spacing: 12) {
          Image(systemName: model.accept == nil ? "magnifyingglass" : "pencil").font(
            .system(size: 17))
          SearchInput(
            text: $text, placeholder: model.placeholder.nonempty ?? model.title,
            submit: { choose(selected) },
            step: { delta in
              selected = max(0, min(filtered.count - 1, selected + delta))
            }
          ).frame(height: 25)
          if !text.isEmpty { IconButton("xmark.circle.fill", "Clear") { text = "" } }
        }.padding(.horizontal, 18).frame(height: 55)
        Divider()
        if !filtered.isEmpty {
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(spacing: 2) {
                ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                  HStack(spacing: 9) {
                    Image(
                      systemName: model.multiple == nil
                        ? item.icon : checked.contains(item.id) ? "checkmark.circle.fill" : "circle"
                    ).frame(width: 22)
                    Text(item.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    Spacer()
                    Text(item.detail).font(.caption).opacity(0.65)
                    if !item.shortcut.isEmpty {
                      Text(item.shortcut).font(.system(size: 12)).padding(.horizontal, 5).padding(
                        .vertical, 2
                      ).background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
                    }
                  }
                  .padding(.horizontal, 10).frame(height: 34)
                  .background(
                    selected == index ? Color.primary.opacity(0.13) : .clear,
                    in: RoundedRectangle(cornerRadius: 7)
                  )
                  .contentShape(Rectangle()).onTapGesture { choose(index) }
                  .id(item.id)
                }
              }.padding(7)
            }.frame(height: min(362, CGFloat(filtered.count) * 36 + 14))
              .onChange(of: selected) { _, n in
                if filtered.indices.contains(n) { proxy.scrollTo(filtered[n].id) }
              }
              .onChange(of: text) { _, _ in
                if let id = filtered.first?.id { proxy.scrollTo(id, anchor: .top) }
              }
          }
        } else if model.accept != nil {
          Button {
            choose(0)
          } label: {
            HStack {
              Text(model.confirm)
              Spacer()
              Image(systemName: "return")
            }.padding(10).background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
          }.buttonStyle(.plain).padding(8)
        } else {
          Text("No matches").foregroundStyle(.secondary).frame(height: 68)
        }
        if let finish = model.multiple {
          Divider()
          HStack {
            Text("\(checked.count) selected").foregroundStyle(.secondary)
            Spacer()
            Button(model.confirm) {
              ws.dismiss(cancel: false)
              finish(model.choices.map(\.id).filter { checked.contains($0) })
            }.keyboardShortcut(.return, modifiers: .command)
          }.padding(12)
        }
      }
      .frame(maxWidth: 580)
      .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 17))
      .overlay(RoundedRectangle(cornerRadius: 17).stroke(.primary.opacity(0.18), lineWidth: 0.8))
      .shadow(color: .black.opacity(0.32), radius: 32, y: 10).padding(.horizontal, 24).padding(
        .top, 68)
    }
    .onAppear {
      text = model.text
      checked = model.checked
    }
    .onChange(of: text) { _, _ in selected = 0 }
    .onChange(of: ws.paletteStep) { before, after in
      selected = max(0, min(filtered.count - 1, selected + after - before))
    }
  }
  func choose(_ index: Int) {
    if filtered.indices.contains(index) {
      let choice = filtered[index]
      if model.multiple != nil {
        if !checked.insert(choice.id).inserted { checked.remove(choice.id) }
        return
      }
      ws.dismiss(cancel: false)
      choice.run()
    } else if let accept = model.accept {
      ws.dismiss(cancel: false)
      accept(text)
    }
  }
}
@MainActor enum SettingsPanel {
  static var window: NSWindow?
  static func show(_ ws: Workspace, section: String = "Interface") {
    let win =
      window
      ?? NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 610),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
        defer: false)
    win.title = "Settings"
    win.isReleasedWhenClosed = false
    win.contentView = NSHostingView(rootView: Preferences(ws: ws, section: section))
    if window == nil { win.center() }
    window = win
    win.makeKeyAndOrderFront(nil)
  }
}
struct SearchInput: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let submit: () -> Void
  let step: (Int) -> Void
  final class Field: NSTextField {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, let w = self.window else { return }
        w.makeFirstResponder(self)
      }
    }
  }
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: SearchInput
    init(_ parent: SearchInput) { self.parent = parent }
    func controlTextDidChange(_ note: Notification) {
      if let field = note.object as? NSTextField { parent.text = field.stringValue }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
      switch sel {
      case #selector(NSResponder.insertNewline(_:)): parent.submit()
      case #selector(NSResponder.moveUp(_:)): parent.step(-1)
      case #selector(NSResponder.moveDown(_:)): parent.step(1)
      default: return false
      }
      return true
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSTextField {
    let f = Field()
    f.delegate = context.coordinator
    f.font = .systemFont(ofSize: 17)
    f.isBordered = false
    f.drawsBackground = false
    f.focusRingType = .none
    f.placeholderString = placeholder
    f.lineBreakMode = .byClipping
    f.cell?.isScrollable = true
    return f
  }
  func updateNSView(_ f: NSTextField, context: Context) {
    context.coordinator.parent = self
    if f.stringValue != text { f.stringValue = text }
  }
}
