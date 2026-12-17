import SwiftUI

struct UpdateControls: View {
  @ObservedObject var ws: Workspace
  @ObservedObject private var model = Updates.shared
  @State private var preferences = false
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        if model.phase.busy {
          ProgressView().controlSize(.small)
        } else if model.phase == .current || model.phase == .ready {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(
            Color(red: 0.64, green: 0.70, blue: 0.53)
          ).font(.title2)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(model.headline).fontWeight(.medium)
          if !model.message.isEmpty {
            Text(model.message).font(.system(size: 11.5)).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          } else {
            TimelineView(.periodic(from: .now, by: 60)) { _ in
              HStack(spacing: 4) {
                if model.phase != .idle { Text("Saurus \(model.installed) ·") }
                if let last = model.checked {
                  Text("Last checked \(last, style: .relative) ago")
                } else {
                  Text("Build \(model.installedBuild)")
                }
              }.font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
          }
          if let progress = model.progress { ProgressView(value: progress).frame(width: 160) }
        }.accessibilityElement(children: .combine)
        Spacer()
        if model.canCancel {
          Button("Cancel") { model.cancelTransfer() }.buttonStyle(.bordered)
        } else if model.phase == .ready && model.intent == .whenIdle {
          Button("Cancel") { model.stopWaiting() }.buttonStyle(.bordered)
        }
        Button(model.phase.button) { model.accept() }.buttonStyle(.bordered)
          .disabled(model.phase.busy).buttonBorderShape(.capsule)
      }.padding(.vertical, 8).frame(minHeight: 55)
      Divider()
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Update Channel")
          Text(model.channel.detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
        Spacer()
        Picker(
          "Update Channel",
          selection: Binding(
            get: { model.channel }, set: { _ = model.setChannel($0) })
        ) {
          ForEach(ReleaseChannel.allCases, id: \.self) { channel in
            Text(channel.rawValue.capitalized).tag(channel)
          }
        }.labelsHidden().buttonStyle(.plain).fixedSize().disabled(!model.phase.canChangeChannel)
        Button {
          preferences = true
        } label: {
          Image(systemName: "info.circle").font(.system(size: 14))
        }.buttonStyle(.plain).accessibilityLabel("Automatic Updates").help("Automatic Updates")
      }.frame(minHeight: 54)
    }.contextMenu {
      if model.remoteFeed == nil {
        Button("Choose Update Folder…") { model.selectFolder() }.disabled(
          !model.phase.canChangeChannel)
      }
      Button("Copy Version Info") {
        let p = NSPasteboard.general
        p.clearContents()
        p.setString(ws.serverVersion.report, forType: .string)
      }
    }.sheet(isPresented: $preferences) { UpdatePreferences(model: model) }
  }
}

private struct UpdatePreferences: View {
  @ObservedObject var model: Updates
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        HStack {
          Text("Check for updates")
          Spacer()
          Picker(
            "Check for updates",
            selection: Binding(get: { model.frequency }, set: { model.setFrequency($0) })
          ) {
            ForEach(CheckFrequency.allCases, id: \.self) { f in Text(f.label).tag(f) }
          }.labelsHidden().buttonStyle(.plain).fixedSize()
        }.frame(height: 38)
        Divider()
        switchRow(
          "Download new updates when available",
          "Downloads updates in the background and asks to install.",
          flag: Binding(
            get: { model.automation != .notify },
            set: { model.setAutomation($0 ? .download : .notify) })
        )
        .disabled(model.automation == .install)
        Divider()
        switchRow(
          "Install updates automatically",
          "Waits until Saurus is not visible and then relaunches.\nSessions will continue to run uninterrupted.",
          flag: Binding(
            get: { model.automation == .install },
            set: { model.setAutomation($0 ? .install : .download) }))
      }.padding(.horizontal, 10)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12)).padding(20)
      Divider()
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).controlSize(.large)
      }.padding(.horizontal, 16).frame(height: 62)
    }.frame(width: 480).toggleStyle(.switch).font(.system(size: 13.25))
      .background(scheme == .dark ? Color(white: 0.071) : Color(nsColor: .windowBackgroundColor))
      .tint(Color(red: 0.89, green: 0.32, blue: 0.17))
  }
  private func switchRow(_ title: String, _ detail: String, flag: Binding<Bool>) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
        Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineSpacing(3)
      }
      Spacer()
      Toggle(title, isOn: flag).labelsHidden()
    }.padding(.vertical, 7)
  }
}

extension Workspace {
  func updateAction(_ name: String, _ args: Object, reply: ((Object) -> Void)? = nil) {
    let model = Updates.shared
    switch name {
    case "client.update.check":
      model.check(reply: reply)
      return
    case "client.update.status":
      if reply == nil { SettingsPanel.show(self, section: "General") }
    case "client.update.accept":
      if reply == nil { SettingsPanel.show(self, section: "General") }
      model.accept()
    case "client.update.accept_when_idle": model.install(whenIdle: true)
    case "client.update.install": model.install(whenIdle: false)
    case "client.update.set_channel":
      if let channel = ReleaseChannel(rawValue: args.text("channel")) {
        if !model.setChannel(channel) { show("An update is in progress.") }
      } else {
        palette = Palette(
          title: "Set Update Channel",
          choices: ReleaseChannel.allCases.map { track in
            Choice(
              id: track.rawValue, title: track.rawValue.capitalized, detail: track.detail,
              icon: "arrow.down.circle",
              run: { _ = model.setChannel(track) })
          })
      }
    case "client.update.set_automation":
      if let level = UpdateAutomation(rawValue: args.text("level")) {
        model.setAutomation(level)
      } else {
        palette = Palette(
          title: "Set Update Automation",
          choices: UpdateAutomation.allCases.map { level in
            Choice(
              id: level.rawValue, title: level.rawValue.capitalized, icon: "arrow.down.circle",
              run: { model.setAutomation(level) })
          })
      }
    default: return
    }
    reply?(model.status)
  }
}
