import SwiftUI

struct DiagnosticsView: View {
  @ObservedObject private var model = DiagnosticsModel.shared
  @Environment(\.colorScheme) private var scheme
  private let selection = Color(red: 0.89, green: 0.32, blue: 0.17)
  @State private var expanded = Set<UUID>()
  private var section: DiagnosticSection { model.section ?? .server }
  private func title(_ page: DiagnosticSection) -> String {
    page == .server && model.usesRex ? LocalServer.rex.title : page.rawValue
  }
  private var status: Object { model.status }
  var body: some View {
    NavigationSplitView {
      List(DiagnosticSection.allCases, selection: $model.section) { page in
        let ink = section == page ? Color.black.opacity(0.85) : Color.primary.opacity(0.88)
        Label {
          Text(title(page)).lineLimit(1).minimumScaleFactor(0.9).foregroundStyle(ink)
        } icon: {
          Image(systemName: page.icon).symbolRenderingMode(.monochrome).foregroundStyle(ink)
        }.tag(page)
          .listRowBackground(
            RoundedRectangle(cornerRadius: 9).fill(section == page ? selection : Color.clear)
              .padding(.horizontal, 10))
      }.listStyle(.sidebar).environment(\.defaultMinListRowHeight, 32)
        .navigationSplitViewColumnWidth(min: 144, ideal: 144, max: 235)
    } detail: {
      Group {
        switch section {
        case .binary: binary
        case .server: server
        case .api: api
        case .sync: sync
        case .network: NetworkDiagnostics()
        case .gpu: GPUDiagnostics()
        }
      }.scrollContentBackground(.hidden)
        .background(scheme == .dark ? Color(white: 0.071) : Color(nsColor: .windowBackgroundColor))
        .navigationTitle(title(section)).navigationSubtitle("Diagnostics")
        .inspector(isPresented: $model.inspect) {
          inspector.inspectorColumnWidth(min: 205, ideal: 280, max: 380)
        }
        .toolbar {
          if section == .server && !model.usesRex {
            ToolbarItemGroup(placement: .primaryAction) {
              Button {
                toggleServer()
              } label: {
                Label(
                  model.isRunning ? "Stop Server" : "Start Server",
                  systemImage: model.isRunning ? "stop.fill" : "play.fill")
              }
              Button {
                model.log.contents = ""
              } label: {
                Label("Clear Logs", systemImage: "text.badge.xmark")
                  .environment(\.layoutDirection, .rightToLeft)
                  .overlay(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.45)).frame(width: 1, height: 16)
                      .offset(x: -10)
                  }
              }.disabled(model.log.contents.isEmpty)
            }
          }
          if #available(macOS 26, *), section == .server {
            ToolbarSpacer(.fixed, placement: .primaryAction)
          }
          ToolbarItem(placement: .primaryAction) {
            Button {
              model.inspect.toggle()
            } label: {
              Label(model.inspect ? "Hide Inspector" : "Show Inspector", systemImage: "info.circle")
            }
          }
        }
    }.frame(minWidth: 750, minHeight: 480)
      .tint(selection)
      .task { await model.monitor() }
      .task { await model.checksum() }
      .onChange(of: section, initial: true) { _, value in
        if value == .api { model.connect() } else { model.disconnect() }
      }
      .onChange(of: model.calls.map(\.id) + model.events.map(\.id)) { _, ids in
        if !expanded.isEmpty { expanded.formIntersection(ids) }
      }
      .onDisappear { model.disconnect() }
  }
  private func toggleServer() {
    if model.isRunning { model.stopServer() } else { AppPresence.shared.startLocalServer() }
  }
  private func indicator(_ ready: Bool, _ title: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
        .font(.system(size: 18)).foregroundStyle(
          ready ? Color(red: 0.64, green: 0.70, blue: 0.53) : .orange)
      Text(title).fontWeight(.semibold)
    }
  }
  private func copy(_ value: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(value, forType: .string)
  }
  private func value(_ name: String, _ text: String, copyable: Bool = false) -> some View {
    LabeledContent(name) {
      Text(text).textSelection(.enabled).font(.system(size: 12, design: .monospaced)).lineLimit(4)
      if copyable {
        Button {
          copy(text)
        } label: {
          Image(systemName: "doc.on.doc")
        }.buttonStyle(.plain).help("Copy " + name)
      }
    }
  }
  private var binary: some View {
    Form {
      let ready = FileManager.default.isExecutableFile(atPath: model.executable.path)
      indicator(
        ready, ready ? "Included Saurus Server ready" : "Included Saurus Server unavailable")
      Section("Installation") {
        value("Kind", "Included with Saurus.app")
        value(
          "Version",
          Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown",
          copyable: true)
        value("Executable", model.executable.path, copyable: true)
        value(
          "Final SHA-256", model.hash.isEmpty ? "Calculating…" : model.hash,
          copyable: !model.hash.isEmpty)
      }
    }.formStyle(.grouped)
  }
  private var server: some View {
    GeometryReader { geo in
      let wide = geo.size.width > 750
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            indicator(
              model.isRunning,
              model.usesRex ? (model.isRunning ? "Connected to Rex Server" : "Rex Server is offline")
                : (model.isRunning ? "Saurus Server is running" : "Saurus Server is stopped"))
            Spacer()
            if !model.usesRex {
              Button(model.isRunning ? "Stop Server" : "Start Server") { toggleServer() }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(nil)
            }
          }.padding(.horizontal, 10).frame(height: 46).background(
            .primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
          Text(model.usesRex ? "Saurus Server Logs" : "Live Logs").fontWeight(.semibold).padding(.leading, 10).padding(.top, 30).padding(
            .bottom, 12
          ).accessibilityAddTraits(.isHeader)
          ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical]) {
              VStack(alignment: .leading, spacing: 0) {
                Text(model.log.contents.nonempty ?? "No server output yet.")
                  .font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                  .foregroundStyle(model.log.contents.isEmpty ? .secondary : .primary)
                  .fixedSize()
                Color.clear.frame(height: 1).id("tail")
              }.padding(.horizontal, 20).padding(.vertical, 21)
            }.defaultScrollAnchor(.topLeading, for: .alignment)
              .frame(maxWidth: .infinity, alignment: .topLeading)
              .frame(height: max(190, geo.size.height - 144), alignment: .topLeading)
              .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
              .onChange(of: model.log.next) { _, _ in proxy.scrollTo("tail", anchor: .bottomLeading)
              }
          }
        }.frame(maxWidth: 704, alignment: .leading).padding(.horizontal, wide ? 24 : 20)
          .frame(maxWidth: .infinity).padding(.vertical, 20)
      }
    }
  }
  private var api: some View {
    Form {
      Picker("Host", selection: Binding(get: { model.hostID }, set: { model.selectHost($0) })) {
        ForEach(model.hosts) { host in Text(host.label).tag(host.id) }
      }
      Section("Invoke") {
        TextField("Method", text: $model.method)
        VStack(alignment: .leading) {
          Text("JSON Payload")
          TextEditor(text: $model.payload).font(.system(size: 12, design: .monospaced)).frame(
            minHeight: 58
          )
          .accessibilityLabel("JSON Payload")
          HStack {
            Text("Leave blank to omit the payload, or enter {} for an empty object.").font(.caption)
              .foregroundStyle(.secondary)
            Spacer()
            Button("Send") { model.invoke() }.keyboardShortcut(.return, modifiers: .command)
              .disabled(!model.canSend)
          }
          if !model.canSend && model.connection != "Connected · Subscribed" {
            HStack {
              Text(model.connection).foregroundStyle(.secondary)
              Button("Reconnect") { model.connect() }
            }
          }
        }
      }
      transcript(false)
      transcript(true)
    }.formStyle(.grouped)
  }
  private func transcript(_ event: Bool) -> some View {
    let data = event ? model.events : model.calls
    return Section(event ? "Events" : "Calls") {
      HStack {
        if event { Text("All Sessions") }
        Text("\(data.count) recorded").foregroundStyle(.secondary)
        Spacer()
        Button("Clear") { if event { model.events = [] } else { model.calls = [] } }.disabled(
          data.isEmpty)
      }
      if data.isEmpty {
        Text(event ? "Waiting for Saurus events." : "No API calls yet.").foregroundStyle(.secondary)
      }
      ForEach(data) { entry in
        DisclosureGroup(
          isExpanded: Binding(
            get: { expanded.contains(entry.id) },
            set: { open in
              if open { expanded.insert(entry.id) } else { expanded.remove(entry.id) }
            }
          )
        ) {
          Text(entry.body).textSelection(.enabled).font(.system(size: 11, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
          HStack {
            if entry.failed {
              Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Text(entry.name).font(.system(size: 12, design: .monospaced))
            Spacer()
            Text(entry.at, style: .time).foregroundStyle(.secondary)
          }.contentShape(Rectangle()).onTapGesture {
            if expanded.remove(entry.id) == nil { expanded.insert(entry.id) }
          }
        }
      }
    }
  }
  private var sync: some View {
    Form {
      if let ws = model.workspace {
        Section("Terminal Policy") {
          value("Scheme", ws.dark ? "Dark" : "Light")
          value("Cursor Style", ws.style)
          value("Cursor Blink", ws.option("terminal.cursor.blink"))
          value("Option Key", ws.option("terminal.keyboard.option"))
          value("Event Sessions", String(ws.hosts.flatMap(\.sessions).count))
          value("Hosts", String(ws.hosts.count))
        }
        ForEach(ws.hosts) { host in
          Section(host.label) {
            value("State", host.connected ? "Connected" : host.status)
            value("Watched panes", String(host.watching.count))
            ForEach(host.sessions) { session in
              DisclosureGroup(session.label) {
                ForEach(session.tabs) { tab in value(ws.displayTitle(tab).name, "\(tab.blocks.count) panes") }
              }
            }
          }
        }
      }
    }.formStyle(.grouped)
  }
  private var inspector: some View {
    Form {
      switch section {
      case .binary:
        Section("Launch") {
          Text("Command")
          Text(model.launch).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          Button("Copy launch command") { copy(model.launch) }
        }
      case .server:
        Section("Shared Server") {
          value("PID", status["pid"].map { String(describing: $0) } ?? "–")
          value("Endpoint", status.text("endpoint").nonempty ?? model.workspace?.local.address ?? "")
          value("Started", status.text("started_at"))
        }
        Section("Server Build") {
          value("Version", status.text("version").nonempty ?? model.workspace?.local.serverBuild?.label ?? "")
          value("API", status["api_revision"].map { String(describing: $0) } ?? "–")
        }
      case .api:
        Section("Connection") { value("State", model.connection) }
        Section("Transcript") {
          value("Calls", String(model.calls.count))
          value("Events", String(model.events.count))
        }
        Section("Attached clients") {
          Picker("Session", selection: $model.sessionID) {
            Text("Select a session").tag("")
            ForEach(model.host?.sessions ?? []) { s in Text(s.label).tag(s.id) }
          }.onChange(of: model.sessionID) { _, _ in
            model.clients = []
            model.refreshClients()
          }
          Button("Refresh") { model.refreshClients() }.disabled(model.sessionID.isEmpty)
          ForEach(model.clients.indices, id: \.self) { i in
            let info = model.clients[i].object("info")
            value(info.text("label").nonempty ?? info.text("name"), info.text("kind"))
          }
        }
      case .sync:
        Section("SaurusSync") {
          Text("Shows the terminal settings, hosts and sessions for this Saurus window.")
        }
      case .network:
        Section("Network") {
          Text(
            "Press Record to trace the traffic between Saurus and its helper. The timeline stores timing, methods and byte counts in memory. Record from Launch applies at the next app launch."
          )
        }
      case .gpu:
        Section("GPU") {
          Text(
            "These readings include all software using the GPU. WindowServer composites the terminal surfaces. Memory shows the current app's Metal allocations."
          )
        }
      }
    }.formStyle(.grouped)
  }
}
