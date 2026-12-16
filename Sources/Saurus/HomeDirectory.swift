import AppKit
import CryptoKit
import SwiftUI

struct HomeDirectory {
  var endpoint = ""
  var title = ""
  var online = true
  var warning = ""
  var rows = [Object]()
  var remote: Bool { !endpoint.isEmpty }
  static var configured: Bool {
    let env = ProcessInfo.processInfo.environment
    let home = env["HOME"] ?? NSHomeDirectory()
    let path = env["SAURUS_HOME"]?.nonempty ?? home + "/.local/state/saurus"
    return env["SAURUS_HOME_SERVER"]?.nonempty != nil
      || FileManager.default.fileExists(atPath: path + "/home.json")
  }

  init() {}
  init(reply: Object) {
    let info = reply.object("home")
    guard info["this_machine"] as? Bool == false else { return }
    endpoint = info.text("endpoint")
    title = info.text("label")
    online = info["reached"] as? Bool == true
    warning = reply.rows("warnings").map { $0.text("message") }.joined(separator: "\n")
    for row in reply.rows("hosts") where row.text("from") == "home" {
      let record = row.object("host")
      let key = record.text("id")
      guard key.hasPrefix("host:"), UUID(uuidString: String(key.dropFirst(5))) != nil,
        let endpoints = record["endpoints"] as? [String], let first = endpoints.first,
        !first.isEmpty, !record.text("label").isEmpty
      else { continue }
      // Trust is scoped to this source and the complete ordered address list.
      // A label or icon edit leaves an existing connection in place.
      let data = (try? JSONEncoder().encode([endpoint, key] + endpoints)) ?? Data()
      let token = Data(SHA256.hash(data: data)).base64EncodedString()
      rows.append([
        "host_id": key, "label": record.text("label"), "endpoints": endpoints,
        "address": first, "record": record, "home_token": token,
      ])
    }
  }

  func merged(_ local: [Object]) -> [Object] {
    let names = Set(local.map { $0.text("label").lowercased() })
    let ids = Set(local.map { $0.text("host_id") })
    guard remote else { return local }
    return
      (local
      + rows.filter {
        !ids.contains($0.text("host_id")) && !names.contains($0.text("label").lowercased())
      }).sorted {
        $0.text("label").localizedCaseInsensitiveCompare($1.text("label")) == .orderedAscending
      }
  }
}

extension Workspace {
  // All host mutations use the same lock, identity check and durable queue as
  // the CLI. No terminal input or shell parsing is involved in passing a name.
  func directoryCommand(_ args: [String]) async throws -> Data {
    let executable =
      helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    let agent = SSHAgent(prefs)
    return try await Task.detached(priority: .userInitiated) {
      let task = Process()
      task.executableURL = executable
      task.arguments = ["--autostart=false"] + args
      let pipe = Pipe()
      task.standardInput = FileHandle.nullDevice
      task.standardOutput = pipe
      task.standardError = pipe
      if let path = agent.path, path.hasPrefix("/") {
        var env = ProcessInfo.processInfo.environment
        env["SAURUS_SSH_AGENT_SOCKET"] = path
        task.environment = env
      }
      try task.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      task.waitUntilExit()
      if task.terminationStatus != 0 {
        let message = String(decoding: data.suffix(1024), as: UTF8.self)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        throw NSError(
          domain: "Saurus", code: Int(task.terminationStatus),
          userInfo: [
            NSLocalizedDescriptionKey: message.nonempty ?? "Unable to update the host list."
          ])
      }
      return data
    }.value
  }

  func reloadHome(_ command: [String] = []) async throws {
    homeRequest += 1
    let token = homeRequest
    homeBusy = true
    defer { if homeRequest == token { homeBusy = false } }
    if !command.isEmpty { _ = try await directoryCommand(command) }
    var updated = HomeDirectory()
    if HomeDirectory.configured {
      let data = try await directoryCommand(["hosts", "list", "--json"])
      guard let reply = try JSONSerialization.jsonObject(with: data) as? Object,
        !reply.object("home").isEmpty
      else { throw CocoaError(.fileReadCorruptFile) }
      updated = HomeDirectory(reply: reply)
    }
    guard homeRequest == token else { return }
    for ws in AppPresence.shared.relatedWindows(self) where !ws.isQuick {
      if ws !== self && ws.homeBusy { continue }
      ws.homeList = updated
      ws.homeError = ""
      ws.reconcileHosts(ws.lastLocalHosts)
      ws.resolveWindowHost(waitingForDirectory: false)
      ws.refresh()
    }
  }

  func requestHome(_ args: [String] = []) {
    Task { [weak self] in
      guard let self else { return }
      do { try await reloadHome(args) } catch {
        resolveWindowHost(waitingForDirectory: false)
        homeError = error.localizedDescription
        show(homeError)
      }
    }
  }

  func saveHomeHost(_ draft: HostDraft) async throws {
    let record = draft.record
    guard !record.text("label").hasPrefix("-"),
      !draft.endpoints.contains(where: { $0.hasPrefix("-") })
    else {
      throw NSError(
        domain: "Saurus", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Names and addresses cannot start with a dash."])
    }
    let arguments: [String]
    if draft.editing {
      arguments =
        ["edit", draft.original.text("id"), "--label=" + record.text("label")]
        + draft.endpoints.map { "--endpoint=" + $0 }
    } else {
      arguments = ["add", record.text("label")] + draft.endpoints
    }
    try await reloadHome(
      ["hosts", "--expected-home=" + homeList.endpoint]
        + arguments + ["--icon=" + draft.icon])
  }
}

struct HomeSettings: View {
  @ObservedObject var ws: Workspace
  @State private var expanded = false
  @State private var address = ""
  @State private var label = ""
  var body: some View {
    Section {
      DisclosureGroup(isExpanded: $expanded) {
        VStack(alignment: .leading, spacing: 8) {
          if ProcessInfo.processInfo.environment["SAURUS_HOME_SERVER"]?.nonempty != nil {
            Text("SAURUS_HOME_SERVER selects the home for this app.")
              .font(.callout).foregroundStyle(.secondary)
          } else {
            Text(
              "Share a host list across devices. Local entries take priority. Changes made offline sync on the next refresh."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Server address", text: $address).textFieldStyle(.roundedBorder)
            TextField("Name (optional)", text: $label).textFieldStyle(.roundedBorder)
            HStack {
              if HomeDirectory.configured {
                Button("Use This Mac") { ws.requestHome(["home", "unset"]) }
              }
              Spacer()
              Button("Set Home") {
                ws.requestHome([
                  "home", "set", address.trimmingCharacters(in: .whitespacesAndNewlines),
                  "--label=" + label.trimmingCharacters(in: .whitespacesAndNewlines),
                ])
              }.disabled(
                address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  || address.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("-"))
            }.disabled(ws.homeBusy)
          }
        }.padding(.vertical, 6)
      } label: {
        HStack {
          Label("Home Server", systemImage: "house")
          Spacer()
          if ws.homeBusy { ProgressView().controlSize(.small) }
          Text(ws.homeList.title.nonempty ?? "This Mac").lineLimit(1)
            .foregroundStyle(.secondary).help(ws.homeList.endpoint)
          if !ws.homeList.online { Text("Offline").foregroundStyle(.orange) }
          Button {
            ws.requestHome()
          } label: {
            Image(systemName: "arrow.clockwise")
          }.buttonStyle(.borderless).disabled(ws.homeBusy).help("Refresh Hosts")
            .accessibilityLabel("Refresh Hosts")
        }
      }
      if let problem = ws.homeError.nonempty ?? ws.homeList.warning.nonempty {
        Text(problem).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
      }
    }
  }
}
