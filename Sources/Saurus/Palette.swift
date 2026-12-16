import GhosttyTheme
import SwiftUI

// Measure the actual card in window coordinates so the original mouse event
// can continue to the underlying tab, terminal or toolbar without reposting it.
final class ListCardBounds {
  weak var view: NSView?

  @MainActor func outside(_ event: NSEvent) -> Bool {
    guard let view, let window = view.window, event.window === window, !view.bounds.isEmpty,
      window.attachedSheet == nil else { return false }
    return !view.bounds.contains(view.convert(event.locationInWindow, from: nil))
  }
}

struct ListCardAnchor: NSViewRepresentable {
  let card: ListCardBounds
  func makeNSView(context: Context) -> NSView { NSView() }
  func updateNSView(_ view: NSView, context: Context) { card.view = view }
}

extension Workspace {
  func dismissListIfOutside(_ event: NSEvent) {
    if let palette {
      if palette.passesOutsideClicks && palette.card.outside(event) { dismiss() }
    } else if activityPopup != nil && activityCard.outside(event) {
      dismissActivityPopup()
    }
  }
}

struct PaletteView: View {
  @ObservedObject var ws: Workspace
  let model: Palette
  @State var text = ""
  @State var selected = 0
  @State var checked = Set<String>()
  @State private var editing: Choice?
  var body: some View {
    let filtered = model.visibleChoices(text)
    let keys = model.editsShortcuts ? ws.shortcuts.shortcuts : nil
    ZStack(alignment: .top) {
      if model.passesOutsideClicks {
        Color.black.opacity(0.22).allowsHitTesting(false)
      } else {
        Color.black.opacity(0.22).contentShape(Rectangle()).onTapGesture { ws.dismiss() }
      }
      VStack(spacing: 0) {
        if !model.placeholder.isEmpty || !model.requestID.isEmpty {
          Text(model.title).font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 12)
        }
        HStack(spacing: 12) {
          Image(systemName: model.accept == nil ? "magnifyingglass" : "pencil").font(
            .system(size: 17))
          SearchInput(
            text: $text, placeholder: model.placeholder.nonempty ?? model.title,
            submit: { choose(selected, from: model.visibleChoices(text)) },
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
                  let shortcut = keys.map { pretty($0[item.id] ?? "") } ?? item.shortcut
                  HStack(spacing: 9) {
                    if model.multiple != nil {
                      Image(
                        systemName: checked.contains(item.id) ? "checkmark.circle.fill" : "circle"
                      ).frame(width: 22)
                    }
                    if !item.icon.isEmpty { Image(systemName: item.icon).frame(width: 22) }
                    VStack(alignment: .leading, spacing: 2) {
                      Text(item.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                      if !item.subtitle.isEmpty {
                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                      }
                    }
                    Spacer()
                    Text(item.detail).font(.caption).opacity(0.65).lineLimit(1)
                    if !shortcut.isEmpty {
                      Text(shortcut).font(.system(size: 12)).padding(.horizontal, 5).padding(
                        .vertical, 2
                      ).background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
                    }
                  }
                  .padding(.horizontal, 10).frame(height: item.subtitle.isEmpty ? 34 : 48)
                  .background(
                    selected == index ? Color.primary.opacity(0.13) : .clear,
                    in: RoundedRectangle(cornerRadius: 7)
                  )
                  .contentShape(Rectangle()).onTapGesture { choose(index, from: filtered) }
                  .contextMenu {
                    if model.editsShortcuts {
                      Button("Change Shortcut…") {
                        selected = index
                        editing = item
                      }
                    }
                  }
                  .id(item.id)
                }
              }.padding(7)
            }.frame(
              height: min(
                362,
                filtered.prefix(11).reduce(CGFloat(14)) { $0 + ($1.subtitle.isEmpty ? 36 : 50) })
            )
            .onChange(of: selected) { _, n in
              if filtered.indices.contains(n) { proxy.scrollTo(filtered[n].id) }
            }
            .onChange(of: text) { _, _ in
              if let id = filtered.first?.id { proxy.scrollTo(id, anchor: .top) }
            }
          }
        } else if model.accept != nil && !model.allowsOther {
          Button {
            choose(0, from: filtered)
          } label: {
            HStack {
              Text(model.submitLabel(text)).lineLimit(1)
              Spacer()
              Image(systemName: "return")
            }.padding(10).background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
          }.buttonStyle(.plain).padding(8).disabled(model.submitIssue(text) != nil)
        } else {
          Text(model.optionReturn != nil ? "No active forwards" : "No matches")
            .foregroundStyle(.secondary).frame(height: 68)
        }
        if model.editsShortcuts, filtered.indices.contains(selected) {
          Divider()
          HStack(spacing: 16) {
            Spacer()
            Button { editing = filtered[selected] } label: {
              HStack(spacing: 5) {
                Text("Change Shortcut…")
                Text("⌘↩").fontWeight(.medium)
              }
            }.accessibilityLabel("Change Shortcut…")
            Button { choose(selected, from: filtered) } label: {
              Label("Run", systemImage: "return")
            }
          }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 16).frame(height: 35)
        } else if model.multiple != nil {
          Divider()
          HStack {
            Text("\(checked.count) selected").foregroundStyle(.secondary)
            Spacer()
            Button(model.confirm) {
              finishChecked()
            }.keyboardShortcut(.return, modifiers: .command)
          }.padding(12)
        }
      }
      .frame(maxWidth: 580)
      .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 17))
      .background(ListCardAnchor(card: model.card))
      .overlay(RoundedRectangle(cornerRadius: 17).stroke(.primary.opacity(0.18), lineWidth: 0.8))
      .shadow(color: .black.opacity(0.32), radius: 32, y: 10).padding(.horizontal, 24).padding(
        .top, 68)
    }
    .onAppear {
      text = model.text
      checked = model.checked
    }
    .onChange(of: text) { _, _ in selected = 0 }
    .sheet(item: $editing) { choice in ShortcutSheet(ws: ws, choice: choice) }
    .onChange(of: ws.paletteConfirm) { _, _ in
      if model.editsShortcuts {
        guard ws.palette?.id == model.id, filtered.indices.contains(selected) else { return }
        editing = filtered[selected]
      } else if let alternate = model.optionReturn {
        guard ws.palette?.id == model.id, filtered.indices.contains(selected),
          !filtered[selected].id.isEmpty else { return }
        let id = filtered[selected].id
        ws.dismiss(cancel: false)
        alternate(id)
      } else {
        finishChecked()
      }
    }
    .onChange(of: ws.paletteStep) { before, after in
      selected = max(0, min(filtered.count - 1, selected + after - before))
    }
  }
  func finishChecked() {
    guard let finish = model.multiple, ws.palette?.id == model.id else { return }
    ws.dismiss(cancel: false)
    finish(model.choices.map(\.id).filter { checked.contains($0) })
  }
  func choose(_ index: Int, from filtered: [Choice]) {
    guard ws.palette?.id == model.id else { return }
    if filtered.indices.contains(index) {
      let choice = filtered[index]
      if model.multiple != nil {
        if !checked.insert(choice.id).inserted { checked.remove(choice.id) }
        return
      }
      ws.dismiss(cancel: false)
      choice.run()
    } else if let accept = model.accept, !model.allowsOther, model.submitIssue(text) == nil {
      ws.dismiss(cancel: false)
      accept(text)
    }
  }
}
@MainActor enum SettingsPanel {
  static var window: NSWindow?
  static func show(_ ws: Workspace, section: String = "General") {
    MenuContext.shared.activate(ws)
    let win =
      window
      ?? NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 740, height: 520),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false)
    win.title = "Settings - " + PageHistory(section).page
    win.titlebarAppearsTransparent = true
    win.titleVisibility = .hidden
    win.minSize = NSSize(width: 740, height: 520)
    win.toolbarStyle = .unified
    win.appearance = ws.appearanceMode.windowAppearance
    win.isReleasedWhenClosed = false
    win.contentView = NSHostingView(rootView: Preferences(ws: ws, section: section))
    if window == nil {
      win.setFrame(
        NSRect(origin: win.frame.origin, size: NSSize(width: 740, height: 520)), display: false)
      win.center()
    }
    window = win
    win.makeKeyAndOrderFront(nil)
  }
}
struct SearchInput: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let submit: () -> Void
  let step: (Int) -> Void
  var ink: NSColor? = nil
  var accent: NSColor? = nil
  final class Field: NSTextField {
    var accent: NSColor?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, let w = self.window else { return }
        w.makeFirstResponder(self)
        if let accent = self.accent {
          (self.currentEditor() as? NSTextView)?.insertionPointColor = accent
        }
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
    if let ink { f.textColor = ink }
    (f as? Field)?.accent = accent
    if let accent { (f.currentEditor() as? NSTextView)?.insertionPointColor = accent }
    if f.stringValue != text { f.stringValue = text }
  }
}
