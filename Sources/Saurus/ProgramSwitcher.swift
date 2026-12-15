import Foundation

extension Palette {
  static func programs(
    _ records: [Object], block: String, session: String, host: String,
    focus: @escaping () -> Void
  ) -> [Choice] {
    var rows = [Choice]()
    for (index, record) in records.sorted(by: { $0.text("id") < $1.text("id") }).enumerated() {
      let id = record.text("id")
      let app = record.text("effective_app").nonempty ?? record.text("app")
      let message = record.text("msg")
      let title = record.text("title").nonempty ?? app.nonempty ?? id.nonempty ?? message
      guard !title.isEmpty || !record.text("state").isEmpty else { continue }
      var state = record.text("state").capitalized
      if let progress = record["progress"] as? Int, (0...100).contains(progress) {
        state += " \(progress)%"
      }
      let subtitle = [app, id, message].filter { !$0.isEmpty && $0 != title }.joined(
        separator: " · ")
      rows.append(
        Choice(
          id: "program:\(block):\(index):\(id)", title: title.nonempty ?? "Terminal",
          detail: [state, session].filter { !$0.isEmpty }.joined(separator: " · "),
          icon: "waveform.path.ecg",
          keywords: [host, app, id, record.text("kind")].joined(separator: " "),
          subtitle: subtitle, run: focus))
    }
    return rows
  }
}

extension Workspace {
  // Ask only panes that report status. The original palette stays usable while
  // remote replies arrive, and a dismissed search never populates a later one.
  func appendPrograms(to request: UUID) {
    for h in hosts where h.connected {
      guard let bridge = h.bridge else { continue }
      for s in h.sessions {
        for b in s.tabs.flatMap(\.blocks) where b.statusCount > 0 {
          let call = UUID().uuidString
          h.routes[call] = { [weak self, weak h] msg in
            guard let self, let h, self.palette?.id == request, msg["error"] == nil else { return }
            let items = Palette.programs(
              msg.object("payload").rows("records"), block: "\(h.id):\(b.id)", session: s.label,
              host: h.label
            ) { [weak self, weak h] in
              guard let self, let h,
                let tab = h.sessions.flatMap(\.tabs).first(where: { t in
                  t.blocks.contains { $0.id == b.id }
                })
              else { return }
              self.select(h, tab, block: b.id)
            }
            self.palette?.choices.append(contentsOf: items)
          }
          bridge.send(
            "block.method",
            [
              "block_id": b.id, "session_id": s.id, "method": "program_status", "args": Object(),
            ], id: call)
          DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak h] in
            h?.routes.removeValue(forKey: call)
          }
        }
      }
    }
  }
}
