import SwiftUI

struct CanvasCamera: Equatable, Codable {
  var scale: CGFloat = 0.235
  var origin = CGPoint(x: 34, y: 58)
  func project(_ rect: CGRect) -> CGRect {
    CGRect(
      x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale,
      width: rect.width * scale, height: rect.height * scale)
  }
  func zoom(_ value: CGFloat, around point: CGPoint) -> Self {
    let z = max(0.055, min(4, value))
    return Self(
      scale: z,
      origin: CGPoint(
        x: point.x + (origin.x - point.x) * z / scale, y: point.y + (origin.y - point.y) * z / scale
      ))
  }
  static func fit(_ area: CGRect, into size: CGSize) -> Self? {
    guard !area.isNull, area.width > 0, area.height > 0, size.width > 64, size.height > 64 else {
      return nil
    }
    let scale = min(
      4, max(0.055, min((size.width - 42) / area.width, (size.height - 54) / area.height)))
    return Self(
      scale: scale,
      origin: CGPoint(
        x: size.width / 2 - area.midX * scale,
        y: size.height / 2 + 8 - area.midY * scale))
  }
}

struct TerminalCanvas: View {
  struct Entry: Identifiable {
    let tab: Tab
    let block: Block
    var id: String { block.id }
  }

  @ObservedObject var ws: Workspace
  @StateObject var sampler = CanvasSampler()
  @State private var positions = [String: CGPoint]()
  @State private var selected = Set<String>()
  @State private var camera = CanvasCamera()
  @State private var returnTo: CanvasCamera?
  @State private var startPan: CGPoint?
  @State private var drag = CGSize.zero
  @State private var guides: [CGFloat?] = [nil, nil]
  @State private var box: CGRect?
  @State private var pinch: CanvasCamera?
  @State private var hovered: String?
  @State private var toolbar = false
  @State private var loaded = false

  private var entries: [Entry] {
    ws.host.sessions.flatMap(\.tabs).flatMap { tab in
      tab.blocks.map { Entry(tab: tab, block: $0) }
    }
  }
  private var store: String { "canvas." + ws.host.id }
  private func layout(_ items: [Entry], _ size: CGSize) -> [String: CGRect] {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var row: CGFloat = 0
    let wrap = max(700, (size.width - 64) / CanvasCamera().scale)
    var result = [String: CGRect]()
    for e in items {
      let dimensions = sampler.screens[e.id]?.dimensions ?? CanvasScreen().dimensions
      if x > 0 && x + dimensions.width > wrap {
        y += row + 138
        row = 0
        x = 0
      }
      let p = positions[e.id] ?? CGPoint(x: x, y: y)
      result[e.id] = CGRect(origin: p, size: dimensions)
      x += dimensions.width + 88
      row = max(row, dimensions.height)
    }
    return result
  }

  private func projected(_ rect: CGRect, id: String) -> CGRect {
    let frame = camera.project(rect)
    return selected.contains(id) ? frame.offsetBy(dx: drag.width, dy: drag.height) : frame
  }

  var body: some View {
    GeometryReader { g in
      let appearance = TerminalSnapshotStyle(ws)
      let items = entries
      let map = layout(items, g.size)
      ZStack(alignment: .topLeading) {
        backdrop.contentShape(Rectangle()).gesture(selection(map))
          .onTapGesture {
            if let returnTo {
              animate(returnTo)
              self.returnTo = nil
            }
            selected = []
          }
        ForEach(items) { e in
          let frame = projected(map[e.id] ?? .zero, id: e.id)
          if frame.intersects(CGRect(origin: .zero, size: g.size).insetBy(dx: -40, dy: -40))
            || selected.contains(e.id)
          {
            preview(e, frame, appearance)
              .position(x: frame.midX, y: frame.midY - 10)
              .gesture(move(e, map))
              .onTapGesture(count: 2) { ws.select(ws.host, e.tab, block: e.id) }
              .onTapGesture {
                if NSEvent.modifierFlags.contains(.shift) {
                  if !selected.insert(e.id).inserted { selected.remove(e.id) }
                } else {
                  selected = [e.id]
                }
              }
              .onHover { inside in
                if inside { hovered = e.id } else if hovered == e.id { hovered = nil }
              }
              .contextMenu {
                Button("Open Pane") { ws.select(ws.host, e.tab, block: e.id) }
                Button("Zoom") {
                  selected = [e.id]
                  zoomSelection([e.id], map, g.size)
                }
                Button("Fit All") { zoomSelection(Set(map.keys), map, g.size) }
              }
              .zIndex(selected.contains(e.id) ? 1 : 0)
          }
        }
        if let box {
          Rectangle().fill(ws.themeAccent.opacity(0.14)).overlay(
            Rectangle().stroke(ws.themeAccent, lineWidth: 1)
          )
          .frame(width: box.width, height: box.height).position(x: box.midX, y: box.midY)
          .allowsHitTesting(false).zIndex(2)
        }
        controls(map, g.size).zIndex(3)
      }
      .background {
        if ws.palette == nil {
          CanvasScroll { delta, point, zoom in
            returnTo = nil
            if zoom {
              camera = camera.zoom(camera.scale * exp(delta.height / 220), around: point)
            } else {
              camera.origin.x += delta.width
              camera.origin.y += delta.height
            }
          }
        }
      }
      .clipped().environment(\.colorScheme, ws.dark ? .dark : .light)
      .simultaneousGesture(
        MagnifyGesture().onChanged { value in
          let start = pinch ?? camera
          pinch = start
          camera = start.zoom(start.scale * value.magnification, around: value.startLocation)
          returnTo = nil
        }.onEnded { _ in pinch = nil }
      )
      .onAppear {
        if let saved = UserDefaults.standard.data(forKey: store + ".positions"),
          let p = Log.decode([String: CGPoint].self, from: saved, "canvas positions", Log.canvas)
        {
          positions = p
        }
        if let saved = UserDefaults.standard.data(forKey: store + ".camera"),
          let c = Log.decode(CanvasCamera.self, from: saved, "canvas camera", Log.canvas), c.scale > 0
        {
          camera = c
        }
        loaded = true
        update(g.size)
      }
      .onReceive(ws.canvasKeys) { key in handle(key, items, map, g.size) }
      .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
        update(g.size)
      }
      .onDisappear {
        sampler.stop()
        guard loaded else { return }
        let live = Set(entries.map(\.id))
        let points = positions.filter { live.contains($0.key) }
        UserDefaults.standard.set(
          Log.encode(points, "canvas positions", Log.canvas), forKey: store + ".positions")
        UserDefaults.standard.set(
          Log.encode(returnTo ?? camera, "canvas camera", Log.canvas), forKey: store + ".camera")
      }
    }
  }

  private func handle(_ key: String, _ items: [Entry], _ map: [String: CGRect], _ size: CGSize) {
    let midpoint = CGPoint(x: size.width / 2, y: size.height / 2)
    let active =
      items.first(where: { selected.contains($0.id) }) ?? items.first(where: { $0.id == hovered })
      ?? items.first(where: { $0.id == ws.host.block?.id }) ?? items.first
    switch key {
    case "cmd+a": selected = Set(map.keys)
    case "cmd+0":
      returnTo = nil
      zoomSelection(Set(map.keys), map, size)
      returnTo = nil
    case "space":
      if selected.isEmpty, let active { selected = [active.id] }
      zoomSelection(selected, map, size)
    case "enter":
      if let active { ws.select(ws.host, active.tab, block: active.id) }
    case "cmd+=", "shift+cmd+=", "cmd+-":
      animate(camera.zoom(camera.scale * (key == "cmd+-" ? 0.8 : 1.25), around: midpoint))
    case "tab", "shift+tab":
      if let active, let index = items.firstIndex(where: { $0.id == active.id }) {
        let next = items[(index + (key == "tab" ? 1 : items.count - 1)) % items.count]
        selected = [next.id]
        if let rect = map[next.id], let fit = CanvasCamera.fit(rect, into: size) {
          if returnTo != nil {
            animate(fit)
          } else if !CGRect(origin: .zero, size: size).contains(camera.project(rect)) {
            animate(
              CanvasCamera(
                scale: camera.scale,
                origin: CGPoint(
                  x: midpoint.x - rect.midX * camera.scale, y: midpoint.y - rect.midY * camera.scale
                )))
          }
        }
      }
    case "left": camera.origin.x += 64
    case "right": camera.origin.x -= 64
    case "up": camera.origin.y += 64
    case "down": camera.origin.y -= 64
    default: break
    }
  }

  private var backdrop: some View {
    let background = ws.chrome
    let ink = ws.ink
    return Canvas { ctx, size in
      ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background))
      var step = camera.scale * 110
      while step < 14 { step *= 2 }
      while step > 36 { step /= 2 }
      var dots = Path()
      for x in stride(
        from: camera.origin.x.truncatingRemainder(dividingBy: step), to: size.width, by: step)
      {
        for y in stride(
          from: camera.origin.y.truncatingRemainder(dividingBy: step), to: size.height, by: step)
        {
          dots.addEllipse(in: CGRect(x: x, y: y, width: 1.7, height: 1.7))
        }
      }
      ctx.fill(dots, with: .color(ink.opacity(0.17)))
      if let x = guides[0] {
        ctx.fill(
          Path(CGRect(x: x, y: 0, width: 0.6, height: size.height)),
          with: .color(ink.opacity(0.28)))
      }
      if let y = guides[1] {
        ctx.fill(
          Path(CGRect(x: 0, y: y, width: size.width, height: 0.6)),
          with: .color(ink.opacity(0.28)))
      }
    }
  }

  private func preview(_ entry: Entry, _ frame: CGRect, _ appearance: TerminalSnapshotStyle)
    -> some View
  {
    let b = entry.block
    let isSelected = selected.contains(b.id)
    let bright = hovered == b.id || (hovered == nil && b.id == ws.host.block?.id)
    let label = b.label.nonempty ?? entry.tab.label.nonempty ?? ws.displayTitle(b).name
    return VStack(spacing: 0) {
      HStack(spacing: 9) {
        Text(b.cwd.shortPath.nonempty ?? b.program).truncationMode(.tail)
        Spacer(minLength: 0)
        if !label.isEmpty && label != b.cwd.shortPath && label != b.program { Text(label) }
      }.font(.system(size: 12)).lineLimit(1).frame(width: frame.width, height: 20)
        .foregroundStyle(ws.ink.opacity(bright ? 1 : 0.68))
      Group {
        if let screen = sampler.screens[b.id] {
          CanvasPreview(
            screen: screen, appearance: appearance,
            fallbacks: ws.option("terminal.advanced_fonts.fallback_fonts"))
        } else {
          appearance.background.overlay {
            if b.onboarding { Text(SetupPage.current(b.step).title).font(.caption).lineLimit(1) }
            if b.plugin {
              Label(b.name, systemImage: b.methodSymbol).font(.caption).lineLimit(1)
            }
          }.foregroundStyle(appearance.foreground)
        }
      }.frame(width: frame.width, height: frame.height)
        .overlay(
          Rectangle().strokeBorder(
            isSelected
              ? ws.themeAccent : ws.ink.opacity(bright ? 0.28 : 0.13),
            lineWidth: isSelected ? 1 : 0.65))
    }.frame(width: frame.width, height: frame.height + 20).contentShape(Rectangle())
      .accessibilityElement(children: .combine).accessibilityLabel("\(b.name), \(b.cwd.shortPath)")
      .accessibilityAction { ws.select(ws.host, entry.tab, block: b.id) }
  }

  private func controls(_ map: [String: CGRect], _ size: CGSize) -> some View {
    let mid = CGPoint(x: size.width / 2, y: size.height / 2)
    return HStack(spacing: 4) {
      IconButton("minus", "Zoom Out") { animate(camera.zoom(camera.scale / 1.25, around: mid)) }
      Text("\(Int(camera.scale*100))%").font(.caption.monospacedDigit()).frame(width: 41)
      IconButton("plus", "Zoom In") { animate(camera.zoom(camera.scale * 1.25, around: mid)) }
      IconButton(
        "arrow.up.left.and.arrow.down.right", selected.isEmpty ? "Fit All" : "Zoom Selection"
      ) {
        zoomSelection(selected.isEmpty ? Set(map.keys) : selected, map, size)
      }
      IconButton("xmark", "Close Canvas") { ws.perform("canvas.toggle") }
    }.padding(4).background(.regularMaterial, in: Capsule())
      .opacity(toolbar ? 1 : 0).padding(10).contentShape(Rectangle()).onHover { toolbar = $0 }
      .animation(.easeOut(duration: 0.12), value: toolbar).frame(
        maxWidth: .infinity, alignment: .trailing)
  }

  private func zoomSelection(_ keys: Set<String>, _ map: [String: CGRect], _ size: CGSize) {
    if let returnTo {
      animate(returnTo)
      self.returnTo = nil
      return
    }
    let extent = keys.compactMap { map[$0] }.reduce(CGRect.null) { $0.union($1) }
    guard let target = CanvasCamera.fit(extent, into: size) else { return }
    returnTo = camera
    animate(target)
  }
  private func animate(_ target: CanvasCamera) {
    withAnimation(.easeInOut(duration: 0.19)) { camera = target }
  }

  private func selection(_ map: [String: CGRect]) -> some Gesture {
    DragGesture().onChanged { v in
      if NSEvent.modifierFlags.contains(.option) || startPan != nil {
        let p = startPan ?? camera.origin
        startPan = p
        camera.origin = CGPoint(x: p.x + v.translation.width, y: p.y + v.translation.height)
        returnTo = nil
      } else {
        let area = CGRect(origin: v.startLocation, size: v.translation).standardized
        box = area
        selected = Set(map.compactMap { id, r in area.intersects(camera.project(r)) ? id : nil })
      }
    }.onEnded { _ in
      box = nil
      startPan = nil
    }
  }

  private func move(_ entry: Entry, _ map: [String: CGRect]) -> some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { v in
      if !selected.contains(entry.id) { selected = [entry.id] }
      var delta = v.translation
      let moved = selected.compactMap { map[$0] }.reduce(CGRect.null) { $0.union($1) }
      let frame = camera.project(moved).offsetBy(dx: delta.width, dy: delta.height)
      let targets = map.compactMap { id, r in selected.contains(id) ? nil : camera.project(r) }
      let alignment = CanvasSnap.align(frame, with: targets)
      if !NSEvent.modifierFlags.contains(.command) {
        delta.width += alignment.offset.width
        delta.height += alignment.offset.height
        guides = alignment.lines
      } else {
        guides = [nil, nil]
      }
      drag = delta
    }.onEnded { _ in
      for id in selected {
        guard let r = map[id] else { continue }
        positions[id] = CGPoint(
          x: r.minX + drag.width / camera.scale, y: r.minY + drag.height / camera.scale)
      }
      drag = .zero
      guides = [nil, nil]
    }
  }

  private func update(_ size: CGSize) {
    guard drag == .zero, pinch == nil, startPan == nil else { return }
    let items = entries
    let viewport = CGRect(origin: .zero, size: size)
    let live = Set(
      layout(items, size).compactMap { id, r in camera.project(r).intersects(viewport) ? id : nil })
    sampler.refresh(
      ws.host, items.map(\.block),
      priority: live)
  }
}

struct CanvasSnap {
  var lines: [CGFloat?] = [nil, nil]
  var offset = CGSize.zero
  static func align(_ frame: CGRect, with others: [CGRect]) -> Self {
    var result = Self()
    var dx: CGFloat = 5
    var dy: CGFloat = 5
    for other in others {
      for a in [frame.minX, frame.midX, frame.maxX] {
        for b in [other.minX, other.midX, other.maxX] where abs(b - a) < dx {
          dx = abs(b - a)
          result.offset.width = b - a
          result.lines[0] = b
        }
      }
      for a in [frame.minY, frame.midY, frame.maxY] {
        for b in [other.minY, other.midY, other.maxY] where abs(b - a) < dy {
          dy = abs(b - a)
          result.offset.height = b - a
          result.lines[1] = b
        }
      }
    }
    return result
  }
}
