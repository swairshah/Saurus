import SwiftUI

// Executable creators expose a method schema even when they don't provide a
// terminal data channel. This view runs only a method the user chooses.
struct PluginChoice: Identifiable {
  let id, title, creator, detail: String
  static func available(in response: Object) -> [Self] {
    response.rows("creators").flatMap { creator -> [Self] in
      let name = creator.text("name")
      guard !name.isEmpty, !name.hasPrefix("com.superlogical."),
        creator.text("unavailable_reason").isEmpty
      else { return [] }
      return creator.rows("flavors").compactMap { item in
        let flavor = item.text("flavor")
        guard flavor.hasPrefix(name + ".") else { return nil }
        return Self(
          id: flavor, title: item.text("title").nonempty ?? item.text("name"),
          creator: name, detail: item.text("description"))
      }
    }
  }

  static func parameters(_ text: String) -> Object? {
    let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if input.isEmpty { return [:] }
    return (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? Object
  }
}

extension Workspace {
  func openPlugin() {
    let h = host
    guard let sid = h.session?.id else {
      show("Select a session first")
      return
    }
    h.call("block_creator.list") { [weak self, weak h] response in
      guard let self, let h, self.host === h else { return }
      let choices = PluginChoice.available(in: response).map { item in
        Choice(
          id: item.id, title: item.title, detail: item.creator, icon: "puzzlepiece.extension",
          keywords: item.id, subtitle: item.detail
        ) { [weak self, weak h] in
          self?.input("Options for \(item.title)", value: "{}", confirm: "Open") { text in
            guard let options = PluginChoice.parameters(text) else {
              self?.show("Enter a JSON object for block options")
              return
            }
            let spec: Object = ["flavor": item.id, "label": item.title, "options": options]
            h?.openTab(
              "session.new_window",
              [
                "session_id": sid, "focus": true, "layout": ["block": spec],
              ])
          }
        }
      }
      if choices.isEmpty {
        show("No block plugins are running on this server")
      } else {
        palette = Palette(title: "Open Block…", choices: choices)
      }
    }
  }
}

struct PluginPane: View {
  @ObservedObject var ws: Workspace
  let block: Block
  @State private var method = ""
  @State private var parameters = "{}"
  @State private var result = ""
  @State private var description = ""
  @State private var api = Object()
  @State private var sequence = 0

  private func describe() {
    guard block.state != "error" else { return }
    ws.host.call("session.describe_block", ["session_id": block.session, "block_id": block.id]) {
      reply in
      api = reply.object("api").object("methods")
      if method.isEmpty || api[method] == nil { method = api.keys.sorted().first ?? "" }
      description = api.object(method).text("description")
    }
  }
  private func run() {
    guard let args = PluginChoice.parameters(parameters) else {
      result = "Arguments must be a JSON object."
      return
    }
    sequence += 1
    let request = sequence
    result = ""
    ws.host.call(
      "block.method",
      [
        "session_id": block.session, "block_id": block.id, "method": method, "args": args,
      ]
    ) { data in
      guard sequence == request,
        let raw = try? JSONSerialization.data(
          withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
      else { return }
      result = String(decoding: raw, as: UTF8.self)
    }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 13) {
        Label(block.flavor, systemImage: "puzzlepiece.extension")
          .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
          .textSelection(.enabled)
        if block.state == "error" {
          Label(block.message, systemImage: "exclamationmark.triangle")
        } else if !api.isEmpty {
          Picker("Method", selection: $method) {
            ForEach(api.keys.sorted(), id: \.self) { Text($0).tag($0) }
          }.onChange(of: method) {
            sequence += 1
            description = api.object(method).text("description")
            parameters = "{}"
            result = ""
          }
          if !description.isEmpty { Text(description).foregroundStyle(.secondary) }
          HStack {
            TextField("JSON arguments", text: $parameters, axis: .vertical)
              .font(.system(.body, design: .monospaced)).lineLimit(1...10)
              .textFieldStyle(.roundedBorder).onSubmit { run() }
            Button("Run") { run() }.buttonStyle(.borderedProminent)
          }
          if !result.isEmpty {
            Text(result).font(.system(.body, design: .monospaced))
              .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          }
        } else {
          Text("No methods available").foregroundStyle(.secondary)
        }
      }
      .padding(22).frame(maxWidth: 580, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .foregroundStyle(ws.ink)
    .onAppear { describe() }
    .onChange(of: block.state) { describe() }
    .onChange(of: block.methods) { describe() }
  }
}
