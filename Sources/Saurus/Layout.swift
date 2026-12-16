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
        let hidden = tab.layers.filter(\.minimized)
        if !hidden.isEmpty {
          MinimizedPanes(ws: ws, layers: hidden, size: g.size)
        }
      }.coordinateSpace(name: "saurusPaneArea")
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
    guard total.width > 0 && total.height > 0 else { return }
    ws.host.pendingLayerBounds[layer.id] = nil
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
          block.plugin || ws.host.surfaces[part.id] != nil
        {
          let gap: CGFloat =
            parts.count > 1 ? (ws.option("interface.panes.density") == "compact" ? 1 : 3) : 0
          Pane(
            ws: ws, block: block, surface: ws.host.surfaces[part.id], focused: tab.focus == part.id,
            layer: layer,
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
// Use points, so the center target feels the same on a narrow pane and a
// wide display. Give the pointer a little more space to leave the target.
struct DividerDrag {
  private var initial: Double?
  private var snapped = false
  private var previous: Double?

  mutating func update(ratio: Double, translation: Double, extent: Double)
    -> (ratio: Double, alignment: Bool)?
  {
    guard extent > 0, extent.isFinite, translation.isFinite, ratio.isFinite else { return nil }
    if initial == nil {
      initial = ratio
      previous = ratio
      snapped = ratio == 0.5
    }
    let proposed = (initial ?? ratio) + translation / extent
    let wasSnapped = snapped
    snapped = abs(proposed - 0.5) * extent <= (wasSnapped ? 9 : 6)
    let result = snapped ? 0.5 : min(0.92, max(0.08, proposed))
    guard previous != result else { return nil }
    previous = result
    return (result, snapped && !wasSnapped)
  }
}

struct Border: View {
  @ObservedObject var ws: Workspace
  let part: LayoutPart
  let layer: Layer
  let r: CGRect
  @State private var drag = DividerDrag()
  @State private var hovered = false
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
          guard let change = drag.update(
            ratio: ratio, translation: x ? v.translation.width : v.translation.height,
            extent: x ? r.width : r.height
          ) else { return }
          if change.alignment {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
          }
          adjust(change.ratio)
        }.onEnded { _ in drag = DividerDrag() }
      )
      .onTapGesture(count: 2) { adjust(0.5) }
      .offset(x: r.minX + (x ? ratio * r.width - 3 : 0), y: r.minY + (x ? 0 : ratio * r.height - 3))
  }
  func adjust(_ n: Double) {
    guard let b = layer.blocks.first else { return }
    ws.host.pendingSplitRatios[part.id] = nil
    ws.host.call("session.resize_pane", ["block_id": b.id, "split_id": part.id, "ratio": n])
  }
}
struct Pane: View {
  @ObservedObject var ws: Workspace
  let block: Block
  let surface: Surface?
  let focused: Bool
  let layer: Layer
  var move: (CGSize) -> Void
  var finish: () -> Void
  @State var hover = false
  @State var programColor: Color?
  @State var paneSize = CGSize.zero
  @State var slack: CGFloat = 0
  @Environment(\.displayScale) var displayScale
  var paddingBackground: Color {
    let mode = ws.option("interface.pane_padding.color")
    if mode == "always"
      || (mode == "automatic"
        && !["zsh", "bash", "fish", "sh", "nu"].contains(block.program.lowercased()))
    {
      return programColor ?? ws.background
    }
    return ws.background
  }
  func activate() {
    if !focused, let tab = ws.tab { ws.select(ws.host, tab, block: block.id) }
    if layer.floating { ws.host.call("session.raise_layer", ["layer_id": layer.id]) }
  }
  var body: some View {
    VStack(spacing: 0) {
      if ws.headers || layer.floating || ws.revealHeaders {
        header.background(
          ws.enabled("interface.pane_padding.program_background")
            ? paddingBackground : ws.background.opacity(ws.surfaceOpacity))
      }
      if block.plugin {
        PluginPane(ws: ws, block: block)
          .id(block.id)
          .simultaneousGesture(TapGesture().onEnded { activate() })
          .onGeometryChange(for: CGSize.self) {
            $0.size
          } action: {
            paneSize = $0
          }
      } else if let surface {
        TerminalSurfaceView(context: surface.state)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .offset(y: ws.option("developer.experimental.terminal_anchor") == "bottom" ? slack : 0)
          .clipped()
          .onReceive(surface.state.$backgroundColor) { color in
            programColor = Color(
              ws.wideGamut ? .displayP3 : .sRGB, red: Double(color.red) / 255,
              green: Double(color.green) / 255, blue: Double(color.blue) / 255)
          }
          .padding(.horizontal, ws.metric("interface.pane_padding.horizontal")).padding(
            .bottom, ws.metric("interface.pane_padding.vertical")
          ).padding(.top, ws.headers ? 4 : ws.metric("interface.pane_padding.vertical"))
          .opacity(focused ? 1 : ws.metric("interface.inactive_panes.content_opacity") / 100)
          .onReceive(surface.state.$lastDesktopNotificationAt.dropFirst().compactMap { $0 }) { _ in
            // Older helpers have no live event stream. Never resubmit the
            // last published value when SwiftUI mounts the pane again.
            guard !ws.host.supportsTerminalNotifications, ws.host.surfaces[block.id] === surface
            else { return }
            ws.terminalNotification(
              surface.state.lastDesktopNotificationTitle ?? "",
              surface.state.lastDesktopNotificationBody ?? "", for: block, on: ws.host)
          }
          .onReceive(surface.state.$surfaceSize.compactMap { $0 }) { size in
            if size.columns > 1 && size.rows > 1 {
              let extra = Int(size.heightPixels) - Int(size.rows) * Int(size.cellHeightPixels)
              slack = CGFloat(max(0, min(extra, Int(size.cellHeightPixels)))) / displayScale
              if focused, var copy = ws.copyBuffer,
                copy.page != Int(size.rows) || copy.columns != Int(size.columns)
              {
                copy.resize(columns: Int(size.columns), rows: Int(size.rows))
                ws.copyBuffer = copy
              }
              ws.host.attached(block.id, surface)
            }
          }
          .onReceive(surface.state.$isFocused) { v in if v && !focused { activate() } }
          .onAppear { if focused { ws.focus() } }
          .accessibilityLabel("Terminal")
          .overlay {
            if focused, let buffer = ws.copyBuffer {
              CopyOverlay(ws: ws, buffer: buffer, slack: slack)
            }
          }
          .overlay(alignment: .topTrailing) {
            if focused && ws.search { FindBar(ws: ws, state: surface.state) }
          }
          .padding(.trailing, ws.scrollerStyle == .legacy ? TerminalScroller.width : 0)
          .overlay(alignment: .trailing) {
            PaneScrollbar(ws: ws, surface: surface, focused: focused)
              .frame(width: TerminalScroller.width)
          }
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
    .background(paddingBackground.opacity(ws.surfaceOpacity))
    .closeAnchor(ws, ws.host, .pane(block.id))
    .simultaneousGesture(
      MagnifyGesture(minimumScaleDelta: 0.05).onEnded { event in
        guard ws.enabled("interface.keyboard_trackpad.use_gestures"), let tab = ws.tab,
          ws.palette == nil, !ws.canvas, tab.blocks.count > 1
        else { return }
        if (tab.zoom.isEmpty && event.magnification > 1.14)
          || (tab.zoom == block.id && event.magnification < 0.87)
        {
          ws.perform("pane.zoom", ["block_id": block.id])
        }
      }
    )
    .overlay(alignment: .top) {
      if hover && !ws.headers && !ws.revealHeaders && !layer.floating
        && ws.option("interface.panes.headers") == "on_hover"
      {
        header.padding(.trailing, ws.host.uploads[block.id] == nil ? 0 : 28)
          .background(.regularMaterial)
      }
    }
    .overlay(alignment: .topTrailing) {
      // Keep the target in place as the hover-only toolbar appears and
      // disappears, including when the pointer enters the popover.
      if !ws.headers && !ws.revealHeaders && !layer.floating,
        let uploads = ws.host.uploads[block.id]
      {
        UploadsButton(uploads: uploads).background(.regularMaterial, in: Circle())
          .padding(.top, ws.compactPanes ? 2 : 5).padding(.trailing, 7)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .overlay { if ws.customBackdrop?.highlights == true { EdgeHighlight(radius: 10) } }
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
      let bounds =
        surface?.state.attachedPlatformView?.bounds ?? CGRect(origin: .zero, size: paneSize)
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
      if ws.inlineSidebarToggle {
        IconButton("sidebar.left", ws.shortcutHelp("Show Sidebar", "client.sidebar.toggle")) {
          ws.showSidebar(true)
        }
          .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
          .padding(.trailing, 9)
          .frame(
            width: max(0, WorkspaceChrome.toggleX + 6 - ws.sidebarExtent), alignment: .trailing
          )
          .clipped().contentShape(Rectangle())
          .allowsHitTesting(!ws.sidebar).accessibilityHidden(ws.sidebar)
        if ws.showsHistoryButtons && !ws.sidebar { HistoryButtons(ws: ws) }
      }
      ProgramIcon(ws: ws, block: block, selected: true, focused: focused, header: true)
        .frame(width: ws.sidebar ? 15 : 20)
        .overlay(alignment: .topTrailing) {
          if ws.paneIndicator(ws.host, block) == .program("done") {
            ProgramIndicator(reason: .program("done"), dark: ws.dark, background: ws.chrome)
          }
        }
      let title = ws.displayTitle(block)
      let name = Text(title.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
      if layer.floating {
        name
      } else {
        name.draggable(block.id)
      }
      if !title.path.isEmpty {
        Text(title.path).font(.system(size: 13, weight: .medium)).opacity(0.6).lineLimit(1)
          .truncationMode(.middle)
      }
      Status(block: block)
      Spacer(minLength: 0)
      if ws.headers || ws.revealHeaders || layer.floating, let uploads = ws.host.uploads[block.id] {
        UploadsButton(uploads: uploads)
      }
      HStack(spacing: 0) {
        IconButton("rectangle.split.2x1", ws.shortcutHelp("Split Right", "pane.split.right")) {
          ws.perform("pane.split.right", ["block_id": block.id])
        }
        IconButton("rectangle.split.1x2", ws.shortcutHelp("Split Down", "pane.split.down")) {
          ws.perform("pane.split.down", ["block_id": block.id])
        }
        if layer.floating {
          IconButton("minus", ws.shortcutHelp("Minimize Floating Pane", "pane.minimize_floating")) {
            ws.perform("pane.minimize_floating", ["block_id": block.id])
          }
        } else {
          IconButton("rectangle.on.rectangle", ws.shortcutHelp("Float Pane", "pane.float")) {
            ws.perform("pane.float", ["block_id": block.id])
          }.disabled(ws.tab?.blocks.count == 1)
        }
        IconButton(
          ws.tab?.zoom.isEmpty == false
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
          ws.shortcutHelp("Zoom Pane", "pane.zoom")
        ) { ws.perform("pane.zoom", ["block_id": block.id]) }.disabled(ws.tab?.blocks.count == 1)
        IconButton("xmark", ws.shortcutHelp("Close Pane", "pane.close")) {
          ws.perform("pane.close", ["block_id": block.id])
        }
          .disabled(ws.tab?.blocks.count == 1)
      }.opacity(hover ? 1 : 0.89)
    }
    .foregroundStyle(ws.ink).padding(.horizontal, 7)
    .padding(.leading, ws.isQuick && !layer.floating && block.id == layer.blocks.first?.id ? 67 : 0)
    .frame(height: ws.compactPanes ? 28 : 34)
    .padding(
      .top, ws.inlineSidebarToggle ? WorkspaceChrome.centerY - 8 - (ws.compactPanes ? 14 : 17) : 0
    )
    .contentShape(Rectangle())
    .background { if !layer.floating { WindowDragArea() } }
    .onTapGesture(count: 2) { ws.perform("pane.zoom", ["block_id": block.id]) }
    .onTapGesture {
      activate()
      surface?.state.requestFocus()
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { v in
        if layer.floating { move(v.translation) }
      }.onEnded { _ in if layer.floating { finish() } }
    )
    .contextMenu {
      Button("Rename Pane…") {
        ws.rename(.pane(block.id), on: ws.host)
      }
      Button("Copy Pane ID") { ws.perform("pane.copy_id", ["block_id": block.id]) }
      CopySessionLink(
        ws: ws, link: SessionLink(session: block.session, window: block.window, block: block.id))
      Button("Move Pane to New Tab") { ws.perform("pane.move_to_new_tab", ["block_id": block.id]) }
      Button("Move Pane to Tab…") { ws.perform("pane.move_to_tab", ["block_id": block.id]) }
      Button("New Floating Pane") { ws.perform("pane.new_floating", ["block_id": block.id]) }
      Button(ws.paneUnread(ws.host, block) ? "Mark as Read" : "Mark as Unread") {
        ws.markPane(ws.host, block.id)
      }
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

extension Layer {
  func shifted(toward direction: String, from prior: [CGFloat]? = nil) -> [CGFloat]? {
    var next = prior ?? bounds
    guard floating, !minimized, next.count == 4 else { return nil }
    switch direction {
    case "left": next[0] -= 0.05
    case "right": next[0] += 0.05
    case "up": next[1] -= 0.05
    case "down": next[1] += 0.05
    default: return nil
    }
    for i in 0...1 { next[i] = max(0, min(1 - next[i + 2], next[i])) }
    return next == (prior ?? bounds) ? nil : next
  }
}

extension Workspace {
  func movePane(_ id: String, on h: Host, toward direction: String) {
    guard h.connected, let bridge = h.bridge, !h.closingBlocks.contains(id),
      let layer = h.sessions.lazy.flatMap(\.tabs).flatMap(\.layers).first(where: {
        $0.blocks.contains { $0.id == id }
      })
    else { return }
    guard layer.floating else {
      h.call("session.swap_blocks", ["block_id": id, "toward": direction])
      return
    }
    // Repeated key presses may arrive before the previous layout round trip.
    let key = layer.id
    guard let next = layer.shifted(toward: direction, from: h.pendingLayerBounds[key]?.bounds)
    else { return }
    let token = UUID().uuidString
    h.pendingLayerBounds[key] = (token, next)
    h.routes[token] = { [weak self, weak h] reply in
      guard let h, h.pendingLayerBounds[key]?.token == token else { return }
      h.pendingLayerBounds[key] = nil
      if let message = reply.object("error").text("message").nonempty { self?.show(message) }
    }
    bridge.send("session.resize_layer", ["layer_id": key, "bounds": next], id: token)
  }
}
