import SwiftUI

struct WebOriginSettings: View {
  @ObservedObject var ws: Workspace
  @ObservedObject var server: LocalServerSettings
  @State private var pattern = ""
  @State private var confirm = ""
  @State private var issue = ""
  @State private var pending = false
  @FocusState private var editing: Bool

  private var data: Object { server.status.object("websocket_origins") }
  private var saved: [String] { data["configured"] as? [String] ?? [] }
  private var flags: [String] { data["flags"] as? [String] ?? [] }
  private var active: [String] { data["active"] as? [String] ?? [] }
  private var values: [String] { Set(saved + flags + active).sorted() }
  private var candidate: String { pattern.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func change(_ operation: String, _ value: String) {
    let host = ws.local
    guard let bridge = host.bridge, host.connected, !pending else { return }
    pending = true
    issue = ""
    let key = UUID().uuidString
    host.routes[key] = { reply in
      pending = false
      if reply["payload"] is Object {
        if operation == "add" { pattern = "" }
        server.refresh(host)
      } else {
        issue =
          reply.object("error").text("message").nonempty ?? "Couldn’t save web client origins."
      }
    }
    bridge.send(
      "saurus.origins",
      [
        "pattern": value, "operation": operation, "instance_id": server.policy.instance,
      ], id: key)
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak host] in
      host?.routes.removeValue(forKey: key)?([:])
    }
  }

  var body: some View {
    if data.isEmpty {
      Text(ws.local.connected ? "Update the server to manage web clients." : "Server offline")
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.secondary).padding(.vertical, 10)
    } else {
      VStack(alignment: .leading, spacing: 3) {
        Text("Allowed origins")
        Text(
          "These websites can open terminal connections from a permitted device. Changes take effect after the server restarts."
        )
        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
      ForEach(values, id: \.self) { value in
        Divider()
        HStack(spacing: 8) {
          Text(value).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            .lineLimit(2).truncationMode(.middle)
          Spacer()
          if flags.contains(value) {
            Text("Startup flag").foregroundStyle(.secondary)
          } else if !active.contains(value) {
            Text("Pending").foregroundStyle(.secondary)
          } else if !saved.contains(value) {
            Text("Pending removal").foregroundStyle(.secondary)
          }
          if saved.contains(value) {
            Button {
              change("remove", value)
            } label: {
              Image(systemName: "minus.circle").frame(width: 22, height: 22)
            }.buttonStyle(.plain).disabled(pending).accessibilityLabel("Remove \(value)")
          }
        }.frame(minHeight: 35)
      }
      Divider()
      HStack {
        TextField("Origin pattern", text: $pattern, prompt: Text("https://*.example.com"))
          .focused($editing).textFieldStyle(.roundedBorder)
          .onSubmit { if editing && !candidate.isEmpty && !pending { confirm = candidate } }
        Button("Add…") { confirm = candidate }.disabled(candidate.isEmpty || pending)
          .confirmationDialog(
            "Allow \(confirm) to control terminals?",
            isPresented: Binding(
              get: { !confirm.isEmpty }, set: { if !$0 { confirm = "" } }
            ), titleVisibility: .visible, presenting: confirm
          ) { value in
            Button("Allow Origin", role: .destructive) { change("add", value) }
            Button("Cancel", role: .cancel) {}
          } message: { _ in
            Text(
              "Scripts from this origin can run commands and access files as you on an authorized device. Only allow websites you trust."
            )
          }
      }.padding(.vertical, 9)
      if !issue.isEmpty {
        Text(issue).font(.callout).foregroundStyle(.red).padding(.bottom, 8)
      }
      if data["restart_required"] as? Bool == true {
        Divider()
        HStack {
          Text("Restart required").foregroundStyle(.secondary)
          Spacer()
          Button("Restart Server…") { ws.restartLocal() }
        }.frame(minHeight: 38)
      }
    }
  }
}
