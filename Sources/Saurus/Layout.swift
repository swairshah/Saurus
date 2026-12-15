import GhosttyTerminal
import SwiftUI

struct LayoutPart: Identifiable {
  let id: String
  let rect: CGRect
  let split: Bool
  let horizontal: Bool
  let ratio: Double
  init(_ node: Object) {
    let v = node["rect"] as? [Double] ?? [0, 0, 1, 1]
    rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    split = !node.text("split_id").isEmpty
    id = split ? node.text("split_id") : node.text("block_id")
    ratio = node["ratio"] as? Double ?? 0.5
    horizontal = node.text("direction") == "horizontal"
  }
  static func collect(_ node: Object) -> [LayoutPart] {
    let here = LayoutPart(node)
    if !here.split { return [here] }
    return collect(node.object("before")) + collect(node.object("after")) + [here]
  }
  func scaled(_ size: CGSize) -> CGRect {
    CGRect(
      x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width,
      height: rect.height * size.height)
  }
}
struct LayoutView: View {
  @ObservedObject var ws: Workspace
  let tab: Tab
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .topLeading) {
        ForEach(tab.layers) { layer in
          if !layer.minimized
            && (tab.zoom.isEmpty || layer.blocks.contains(where: { $0.id == tab.zoom }))
          {
            LayerView(ws: ws, tab: tab, layer: layer, total: g.size)
          }
        }
        VStack {
          Spacer()
          HStack(spacing: 6) {
            ForEach(tab.layers.filter(\.minimized)) { layer in
              Button {
                ws.host.call("session.set_layer_state", ["layer_id": layer.id, "minimized": false])
              } label: {
                Label(layer.blocks.first?.name ?? "Terminal", systemImage: "rectangle.on.rectangle")
              }
            }
          }
        }.padding(12).frame(maxWidth: .infinity)
      }
    }
  }
}
struct LayerView: View {
  @ObservedObject var ws: Workspace
  let tab: Tab
  let layer: Layer
  let total: CGSize
  @State private var delta = CGSize.zero
  @State private var resize = CGSize.zero
  var floating: Bool { layer.floating && tab.zoom.isEmpty }
  var area: CGRect {
    if !floating { return CGRect(origin: .zero, size: total) }
    return CGRect(
      x: layer.bounds[0] * total.width + delta.width,
      y: layer.bounds[1] * total.height + delta.height,
      width: max(210, layer.bounds[2] * total.width + resize.width),
      height: max(125, layer.bounds[3] * total.height + resize.height))
  }
  func finishMove() {
    let frame = area
    ws.host.call(
      "session.resize_layer",
      [
        "layer_id": layer.id,
        "bounds": [
          frame.minX / total.width, frame.minY / total.height, frame.width / total.width,
          frame.height / total.height,
        ],
      ])
    delta = .zero
    resize = .zero
  }
  var body: some View {
    let size = area.size
    let parts =
      tab.zoom.isEmpty ? LayoutPart.collect(layer.layout) : [LayoutPart(["block_id": tab.zoom])]
    ZStack(alignment: .topLeading) {
      ForEach(parts) { part in
        let r = part.scaled(size)
        if part.split {
          Border(ws: ws, part: part, layer: layer, r: r)
        } else if let block = layer.blocks.first(where: { $0.id == part.id }), block.onboarding {
          Welcome(ws: ws, block: block)
            .frame(width: max(1, r.width - 6), height: max(1, r.height - 6))
            .offset(x: r.minX + 3, y: r.minY + 3)
        } else if let block = layer.blocks.first(where: { $0.id == part.id }),
          let surface = ws.host.surfaces[part.id]
        {
          let gap: CGFloat =
            parts.count > 1 ? (ws.option("interface.panes.density") == "compact" ? 1 : 3) : 0
          Pane(
            ws: ws, block: block, surface: surface, focused: tab.focus == part.id, layer: layer,
            move: { delta = $0 }, finish: finishMove
          )
          .frame(width: max(1, r.width - 2 * gap), height: max(1, r.height - 2 * gap))
          .offset(x: r.minX + gap, y: r.minY + gap)
        }
      }
      if floating {
        Image(systemName: "arrow.down.right").font(.caption).foregroundStyle(.secondary)
          .frame(width: 18, height: 18).contentShape(Rectangle())
          .gesture(
            DragGesture(coordinateSpace: .global).onChanged { resize = $0.translation }.onEnded {
              _ in finishMove()
            }
          )
          .offset(x: size.width - 22, y: size.height - 22)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .shadow(color: .black.opacity(floating ? 0.52 : 0), radius: floating ? 16 : 0, y: 6)
    .offset(x: area.minX, y: area.minY)
  }
}
struct Border: View {
  @ObservedObject var ws: Workspace
  let part: LayoutPart
  let layer: Layer
  let r: CGRect
  @State var initial: CGFloat?
  @State var hovered = false
  var body: some View {
    let x = part.horizontal
    let ratio = part.ratio
    Rectangle().fill(hovered ? Color.accentColor.opacity(0.6) : .clear)
      .frame(width: x ? 6 : r.width, height: x ? r.height : 6).contentShape(Rectangle())
      .onHover { on in
        hovered = on
        if on {
          (x ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
        } else {
          NSCursor.pop()
        }
      }
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { v in
          if initial == nil { initial = ratio }
          let t = x ? v.translation.width / r.width : v.translation.height / r.height
          adjust((initial ?? ratio) + t)
        }.onEnded { _ in initial = nil }
      )
      .onTapGesture(count: 2) { adjust(0.5) }
      .offset(x: r.minX + (x ? ratio * r.width - 3 : 0), y: r.minY + (x ? 0 : ratio * r.height - 3))
  }
  func adjust(_ n: Double) {
    guard let b = layer.blocks.first else { return }
    ws.host.call(
      "session.resize_pane",
      ["block_id": b.id, "split_id": part.id, "ratio": min(0.92, max(0.08, n))])
  }
}
struct Pane: View {
  @ObservedObject var ws: Workspace
  let block: Block
  let surface: Surface
  let focused: Bool
  let layer: Layer
  var move: (CGSize) -> Void
  var finish: () -> Void
  @State var hover = false
  func activate() {
    if !focused { ws.host.call("session.focus_block", ["block_id": block.id]) }
    if layer.floating { ws.host.call("session.raise_layer", ["layer_id": layer.id]) }
  }
  var body: some View {
    VStack(spacing: 0) {
      if ws.headers || layer.floating || ws.revealHeaders { header }
      TerminalSurfaceView(context: surface.state)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, ws.metric("interface.pane_padding.horizontal")).padding(
          .bottom, ws.metric("interface.pane_padding.vertical")
        ).padding(.top, ws.headers ? 4 : ws.metric("interface.pane_padding.vertical"))
        .opacity(focused ? 1 : ws.metric("interface.inactive_panes.content_opacity") / 100)
        .onReceive(surface.state.$lastDesktopNotificationAt.compactMap { $0 }) { _ in
          if !NSApp.isActive && ws.enabled("notifications.macos.terminal_notifications")
            && !ws.muted.contains(block.window)
          {
            ws.notify(
              surface.state.lastDesktopNotificationTitle ?? block.name,
              surface.state.lastDesktopNotificationBody ?? "", block.id)
          }
        }
        .onReceive(surface.state.$surfaceSize.compactMap { $0 }) { size in
          if size.columns > 1 && size.rows > 1 { ws.host.attached(block.id, surface) }
        }
        .onReceive(surface.state.$isFocused) { v in if v && !focused { activate() } }
        .onAppear { if focused { ws.focus() } }
        .accessibilityLabel("Terminal")
        .overlay { if focused, let buffer = ws.copyBuffer { CopyOverlay(ws: ws, buffer: buffer) } }
        .overlay(alignment: .topTrailing) {
          if focused && ws.search { FindBar(ws: ws, state: surface.state) }
        }
      if block.exited {
        HStack {
          Text("Process exited with status \(block.exitCode)").font(.caption).foregroundStyle(
            .secondary)
          Spacer()
          Button("Close") { ws.perform("pane.close", ["block_id": block.id]) }
        }.padding(9)
      }
    }
    .background(ws.background)
    .overlay(alignment: .top) {
      if hover && !ws.headers && !ws.revealHeaders && !layer.floating
        && ws.option("interface.panes.headers") == "on_hover"
      {
        header.background(.regularMaterial)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10).strokeBorder(
        focused && ws.enabled("interface.active_panes.active_border")
          ? ws.borderColor.opacity(ws.metric("interface.active_panes.active_border_opacity") / 100)
          : ws.ink.opacity(focused ? 0.19 : 0.075), lineWidth: 0.85
      ).allowsHitTesting(false)
    )
    .animation(
      ws.option("interface.active_panes.active_border_animation") == "off"
        ? nil : ws.layoutAnimation, value: focused
    )
    .opacity(focused ? 1 : ws.metric("interface.inactive_panes.surface_opacity") / 100)
    .onHover {
      hover = $0
      if $0 && !focused && ws.palette == nil
        && ws.enabled("interface.splits_focus.focus_follows_mouse")
      {
        activate()
      }
    }
    .dropDestination(for: String.self) { items, location in
      guard let source = items.first, source != block.id, source.hasPrefix("block:") else {
        return false
      }
      let bounds = surface.state.attachedPlatformView?.bounds ?? .zero
      let x = location.x / max(1, bounds.width)
      let y = location.y / max(1, bounds.height)
      let vertical = abs(y - 0.5) > abs(x - 0.5)
      if max(abs(x - 0.5), abs(y - 0.5)) < 0.23 {
        ws.host.call("session.swap_blocks", ["block_id": source, "other_block_id": block.id])
      } else {
        ws.host.call(
          "session.move_block",
          [
            "block_id": source, "anchor_block_id": block.id,
            "direction": vertical ? "vertical" : "horizontal",
            "side": (vertical ? y : x) < 0.5 ? "before" : "after",
          ])
      }
      return true
    }
  }
  var header: some View {
    HStack(spacing: 5) {
      ProgramIcon(ws: ws, block: block, selected: true, focused: focused).scaleEffect(0.84)
      Text(
        ws.enabled("terminal.titles.prefer_generated")
          ? block.label.nonempty ?? block.program : block.name
      ).font(.system(size: 13, weight: .semibold)).lineLimit(1).draggable(block.id)
      if !block.path.isEmpty {
        Text(block.path).font(.system(size: 13, weight: .medium)).opacity(0.6).lineLimit(1)
          .truncationMode(.middle)
      }
      Status(block: block)
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        IconButton("rectangle.split.2x1", "Split Pane Right") {
          ws.perform("pane.split.right", ["block_id": block.id])
        }
        IconButton("rectangle.split.1x2", "Split Pane Down") {
          ws.perform("pane.split.down", ["block_id": block.id])
        }
        if layer.floating {
          IconButton("minus", "Minimize Floating Pane") {
            ws.perform("pane.minimize_floating", ["block_id": block.id])
          }
        } else {
          IconButton("rectangle.on.rectangle", "Float Pane") {
            ws.perform("pane.float", ["block_id": block.id])
          }
        }
        IconButton(
          ws.tab?.zoom.isEmpty == false
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
          "Toggle Pane Zoom"
        ) { ws.perform("pane.zoom", ["block_id": block.id]) }
        IconButton("xmark", "Close Pane") { ws.perform("pane.close", ["block_id": block.id]) }
      }.opacity(hover ? 0.92 : 0.27)
    }
    .foregroundStyle(ws.ink).padding(.horizontal, 7).frame(height: 34)
    .contentShape(Rectangle())
    .background { if !layer.floating { WindowDragArea() } }
    .onTapGesture(count: 2) { ws.perform("pane.zoom", ["block_id": block.id]) }
    .onTapGesture {
      activate()
      surface.state.requestFocus()
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { v in
        if layer.floating { move(v.translation) }
      }.onEnded { _ in if layer.floating { finish() } }
    )
    .contextMenu {
      Button("Rename Pane…") {
        ws.input("Rename Pane", value: block.label) {
          ws.host.call("session.set_block_label", ["block_id": block.id, "label": $0])
        }
      }
      Button("Copy Pane ID") { ws.perform("pane.copy_id", ["block_id": block.id]) }
      Button("Move Pane to New Tab") { ws.perform("pane.move_to_new_tab", ["block_id": block.id]) }
      Button("Move Pane to Tab…") { ws.perform("pane.move_to_tab", ["block_id": block.id]) }
      Button("New Floating Pane") { ws.perform("pane.new_floating", ["block_id": block.id]) }
      Button("Close Pane") { ws.perform("pane.close", ["block_id": block.id]) }
    }
  }
}
struct FindBar: View {
  @ObservedObject var ws: Workspace
  let state: TerminalViewState
  @State var text = ""
  @FocusState var active: Bool
  @State var count = 0
  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: "magnifyingglass")
      TextField("Find", text: $text).frame(width: 154).textFieldStyle(.plain).focused($active)
        .onSubmit { ws.perform("client.find.next") }
      Text(String(count)).font(.caption).foregroundStyle(.secondary)
      IconButton("chevron.up", "Previous") { ws.perform("client.find.previous") }
      IconButton("chevron.down", "Next") { ws.perform("client.find.next") }
      IconButton("xmark", "Close") {
        ws.search = false
        ws.focus()
      }
    }.padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)).padding(10)
      .onAppear {
        active = true
        state.onSearch = { if case .total(let n) = $0 { count = n ?? 0 } }
      }
      .onDisappear {
        state.onSearch = nil
        _ = state.performBindingAction("end_search")
      }
      .onChange(of: text) { _, s in _ = state.performBindingAction("search:" + s) }
  }
}
