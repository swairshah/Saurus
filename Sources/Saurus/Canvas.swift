import SwiftUI

struct TerminalCanvas: View {
  @ObservedObject var ws: Workspace
  @State private var positions = [String: CGPoint]()
  @State private var previews = [String: String]()
  @State private var selected = Set<String>()
  @State private var scale: CGFloat = 0.56
  @State private var origin = CGPoint(x: 34, y: 62)
  @State private var startPan: CGPoint?
  @State private var drag = CGSize.zero
  @State private var box: CGRect?
  @State private var zoomStart: CGFloat?
  @State private var enlarged: String?
  private let card = CGSize(width: 408, height: 300)
  private var tabs: [Tab] { ws.host.sessions.flatMap(\.tabs) }
  func rect(_ i: Int, _ t: Tab, _ size: CGSize) -> CGRect {
    let cols = max(1, Int((size.width - 44) / 250))
    var p = positions[t.id] ?? CGPoint(x: (i % cols) * 436, y: (i / cols) * 332)
    if selected.contains(t.id) {
      p.x += drag.width / scale
      p.y += drag.height / scale
    }
    if t.id == enlarged {
      let w = min(size.width - 64, (size.height - 72) * 1.36)
      let h = w / 1.36
      return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
    return CGRect(
      x: p.x * scale + origin.x, y: p.y * scale + origin.y, width: card.width * scale,
      height: card.height * scale)
  }
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .topLeading) {
        Canvas { ctx, size in
          ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.115)))
          let step = max(10, 32 * scale)
          for x in stride(
            from: origin.x.truncatingRemainder(dividingBy: step), to: size.width, by: step)
          {
            for y in stride(
              from: origin.y.truncatingRemainder(dividingBy: step), to: size.height, by: step)
            {
              ctx.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: 1.3, height: 1.3)),
                with: .color(.white.opacity(0.17)))
            }
          }
        }
        .contentShape(Rectangle()).gesture(selection(g.size))
        .onTapGesture {
          selected = []
          enlarged = nil
        }
        ForEach(Array(tabs.enumerated()), id: \.element.id) { i, tab in
          if enlarged == nil || enlarged == tab.id {
            let frame = rect(i, tab, g.size)
            preview(tab, frame: frame)
              .position(x: frame.midX, y: frame.midY)
              .gesture(move(tab, g.size))
              .onTapGesture(count: 2) { ws.select(ws.host, tab) }
              .onTapGesture {
                if NSEvent.modifierFlags.contains(.shift) {
                  if !selected.insert(tab.id).inserted { selected.remove(tab.id) }
                } else {
                  selected = [tab.id]
                }
              }
              .contextMenu {
                Button("Open Tab") { ws.select(ws.host, tab) }
                Button("Zoom") { zoom(tab.id) }
              }
          }
        }
        if let box {
          Rectangle().fill(.blue.opacity(0.14)).overlay(Rectangle().stroke(.blue, lineWidth: 1))
            .frame(width: box.width, height: box.height).position(x: box.midX, y: box.midY)
            .allowsHitTesting(false)
        }
        HStack(spacing: 4) {
          IconButton("minus", "Zoom Out") { setZoom(scale / 1.25, g.size) }
          Text("\(Int(scale*100))%").font(.caption.monospacedDigit()).frame(width: 41)
          IconButton("plus", "Zoom In") { setZoom(scale * 1.25, g.size) }
          IconButton("arrow.up.left.and.arrow.down.right", "Zoom Selection") {
            if let key = selected.first { zoom(key) }
          }
          IconButton("xmark", "Close Canvas") { ws.perform("canvas.toggle") }
        }.padding(4).background(.regularMaterial, in: Capsule()).padding(10).frame(
          maxWidth: .infinity, alignment: .trailing)
      }
      .clipped().environment(\.colorScheme, .dark)
      .simultaneousGesture(
        MagnifyGesture().onChanged { v in
          if zoomStart == nil { zoomStart = scale }
          setZoom((zoomStart ?? scale) * v.magnification, g.size)
        }.onEnded { _ in zoomStart = nil })
    }
    .onAppear {
      if let saved = UserDefaults.standard.data(forKey: "positions"),
        let p = try? JSONDecoder().decode([String: CGPoint].self, from: saved)
      {
        positions = p
      }
      update()
    }
    .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in update() }
  }
  func preview(_ t: Tab, frame: CGRect) -> some View {
    let factor = frame.width / card.width
    return VStack(alignment: .leading, spacing: 0) {
      Text(t.name + " " + t.path).font(.system(size: 12 * factor, weight: .medium)).foregroundStyle(
        selected.contains(t.id) ? .white : .secondary
      ).lineLimit(1).frame(height: 20 * factor)
      Text(previews[t.id] ?? "").font(.system(size: 6 * factor, design: .monospaced))
        .foregroundColor(Color(white: 0.82))
        .lineLimit(35).padding(4 * factor).frame(
          maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
        )
        .background(Color(white: 0.115))
        .overlay(
          Rectangle().stroke(
            selected.contains(t.id) ? Color.blue : Color.white.opacity(0.22), lineWidth: 1))
    }.frame(width: frame.width, height: frame.height).contentShape(Rectangle())
  }
  func zoom(_ key: String) {
    withAnimation(.easeInOut(duration: 0.19)) { enlarged = enlarged == key ? nil : key }
  }
  func setZoom(_ value: CGFloat, _ size: CGSize) {
    let z = max(0.12, min(2.5, value))
    origin = CGPoint(
      x: size.width / 2 + (origin.x - size.width / 2) * z / scale,
      y: size.height / 2 + (origin.y - size.height / 2) * z / scale)
    scale = z
  }
  func selection(_ size: CGSize) -> some Gesture {
    DragGesture().onChanged { v in
      if NSEvent.modifierFlags.contains(.option) || startPan != nil {
        let p = startPan ?? origin
        startPan = p
        origin = CGPoint(x: p.x + v.translation.width, y: p.y + v.translation.height)
      } else {
        let area = CGRect(
          x: v.startLocation.x, y: v.startLocation.y, width: v.translation.width,
          height: v.translation.height
        ).standardized
        box = area
        selected = Set(
          tabs.enumerated().compactMap { i, t in area.intersects(rect(i, t, size)) ? t.id : nil })
      }
    }.onEnded { _ in
      box = nil
      startPan = nil
    }
  }
  func move(_ tab: Tab, _ size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { v in
      guard enlarged == nil else { return }
      if !selected.contains(tab.id) { selected = [tab.id] }
      drag = v.translation
    }.onEnded { _ in
      guard enlarged == nil else { return }
      for (i, t) in tabs.enumerated() where selected.contains(t.id) {
        let r = rect(i, t, size)
        positions[t.id] = CGPoint(x: (r.minX - origin.x) / scale, y: (r.minY - origin.y) / scale)
      }
      drag = .zero
      UserDefaults.standard.set(try? JSONEncoder().encode(positions), forKey: "positions")
    }
  }
  func update() {
    for t in tabs {
      if t.focused?.onboarding == true {
        previews[t.id] = "Welcome to Saurus"
        continue
      }
      ws.host.terminal("format", ["active": true, "trim": true], block: t.focus) { v in
        previews[t.id] = v.text("content")
      }
    }
  }
}
