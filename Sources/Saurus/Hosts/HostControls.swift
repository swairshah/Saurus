import AppKit
import CryptoKit
import SwiftUI

extension Host {
  func detach(_ reason: String, unexpected: Bool = false) {
    if workspace?.local === self { workspace?.sessionAction = nil }
    for queue in uploads.values { queue.stop() }
    uploads.removeAll()
    endConnection(unexpected: unexpected)
    connectionGeneration &+= 1
    // Frozen text and decoded spans survive a disconnect. The server's
    // blob IDs and in-flight reads belong to the old connection.
    if let workspace, workspace.copyBuffer != nil, workspace.host === self {
      workspace.copyBuffer?.formattedHistory = nil
      workspace.copyBuffer?.pendingStyles.removeAll()
    }
    (workspace?.openForwards ?? PortForwards.shared).stopSignIns(for: self)
    desktopSnapshots = DesktopSnapshots()
    pendingTabOrders.removeAll()
    let activeBridge = bridge
    activeBridge?.cancelAllInput()
    bridge = nil
    connected = false
    serverBuild = nil
    legacyProbe?.cancel()
    legacyProbe = nil
    legacyIcons.removeAll()
    status = reason
    watching.removeAll()
    watchedGuides.removeAll()
    closingBlocks.removeAll()
    pendingTabFocus = nil
    cancelSelectionRequest()
    pendingLayerBounds.removeAll()
    pendingSplitRatios.removeAll()
    dividerMoves.reset()
    visibleTabAddress = nil
    parkedTabs.removeAll()
    placement.removeAll()
    surfaces.removeAll()
    replies.removeAll()
    activeBridge?.close(unexpected: unexpected)
    cancelRoutes()
  }
}

extension Workspace {
  func moveHost(_ h: Host, to target: Host) {
    guard hostPreferences.move(h.id, to: target.id, in: hosts.map(\.id)) else { return }
    for ws in AppPresence.shared.relatedWindows(self) where !ws.isQuick {
      ws.hosts = ws.hostPreferences.sorted(ws.hosts)
      ws.objectWillChange.send()
    }
  }

  func disconnectHost(_ h: Host) {
    guard h !== local else { return }
    hostPreferences.pause(h.id, true)
    PortForwards.shared.stop(hostID: h.id)
    for ws in AppPresence.shared.relatedWindows(self) {
      guard let peer = ws.hosts.first(where: { $0.id == h.id }) else { continue }
      if ws.palette?.promptHostID == peer.id { ws.dismiss(cancel: false) }
      peer.detach("Disconnected")
      peer.sessions = []
      if ws.isQuick { ws.window?.orderOut(nil) }
      ws.refresh()
    }
  }

  func reconnectHost(_ h: Host) {
    if h === local {
      if AppPresence.shared.serverPaused {
        AppPresence.shared.startLocalServer()
      } else if h.bridge == nil {
        connect(h)
      }
      return
    }
    let pending = !hostPreferences.accepted(h.approvalToken)
    if pending {
      let alert = NSAlert()
      let source = h.rexToken.isEmpty ? "your home server" : "Rex Server on this Mac"
      alert.messageText = "Connect to \(h.label)?"
      alert.informativeText =
        "This host came from \(source). Allow automatic connections from this Mac to the following addresses?\n\n"
        + h.endpoints.joined(separator: "\n")
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Connect")
      guard alert.runModal() == .alertSecondButtonReturn, hosts.contains(where: { $0 === h }) else {
        return
      }
      hostPreferences.approve(h.approvalToken)
    }
    let wasPaused = pending || hostPreferences.paused.contains(h.id)
    hostPreferences.pause(h.id, false)
    let windows = wasPaused ? AppPresence.shared.relatedWindows(self) : [self]
    for ws in windows {
      guard let peer = ws.hosts.first(where: { $0.id == h.id }),
        !peer.connected, peer.bridge == nil
      else { continue }
      peer.address = peer.endpoints.first ?? peer.address
      ws.retryFromStart(peer)
    }
  }

  @discardableResult func confirmRemoveHost(_ h: Host) -> Bool {
    guard h !== local else { return false }
    let alert = NSAlert()
    alert.messageText = "Remove \(h.label)?"
    alert.informativeText =
      "This removes the host from the saved list and closes its connections and port forwards on this Mac. Programs on the remote server keep running."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Remove Host").hasDestructiveAction = true
    if alert.runModal() == .alertSecondButtonReturn && hosts.contains(where: { $0 === h }) {
      if h.id.hasPrefix("mac:") {
        updateMacHosts(hostPreferences.macHosts.filter { $0.text("id") != h.id })
        hostPreferences.pause(h.id, false)
      } else if !local.connected {
        show("The local server is offline.")
        return false
      } else if !h.homeToken.isEmpty {
        requestHome(["hosts", "--expected-home=" + homeList.endpoint, "remove", h.id])
      } else {
        local.call("hosts.remove", ["id": h.id])
      }
      hostPreferences.setHostShortcuts([], for: h)
      hostPreferences.setPorts([], for: h.record)
      hostPreferences.rememberSessions([], for: h)
      return true
    }
    return false
  }
}

struct HostMenuItems: View {
  @ObservedObject var ws: Workspace
  let host: Host
  let edit: () -> Void
  var body: some View {
    let peers = ws.hosts.filter { $0 !== ws.local }
    if host.connected || host.bridge != nil {
      Button("Disconnect") { ws.disconnectHost(host) }
    } else {
      Button(ws.hostPreferences.accepted(host.approvalToken) ? "Reconnect" : "Connect") {
        ws.reconnectHost(host)
      }
    }
    Button("Edit Host…", action: edit)
    if peers.count > 1, let index = peers.firstIndex(where: { $0 === host }) {
      Divider()
      Button("Move Host Up") {
        if index > 0 { ws.moveHost(host, to: peers[index - 1]) }
      }.disabled(index == 0)
      Button("Move Host Down") {
        if index + 1 < peers.count { ws.moveHost(host, to: peers[index + 1]) }
      }.disabled(index + 1 >= peers.count)
    }
    Divider()
    Button("Remove Host…", role: .destructive) {
      ws.confirmRemoveHost(host)
    }.disabled(!ws.local.connected && !host.id.hasPrefix("mac:"))
  }
}

struct RemoteHostRow: View {
  @ObservedObject var ws: Workspace
  let host: Host
  let edit: () -> Void
  @State private var targeted = false
  @ViewBuilder var actions: some View {
    HostMenuItems(ws: ws, host: host, edit: edit)
  }
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: host.icon).font(.title3).frame(width: 24)
      VStack(alignment: .leading, spacing: 3) {
        Text(host.label).lineLimit(1).truncationMode(.tail)
        Text(host.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          .truncationMode(.middle).help(host.endpoints.joined(separator: "\n"))
      }
      Spacer(minLength: 4)
      if host.connected {
        Circle().fill(.green).frame(width: 7, height: 7).accessibilityHidden(true)
        Text("Connected").font(.callout).foregroundStyle(.secondary)
      } else if host.bridge != nil {
        ProgressView().controlSize(.small)
        Button("Cancel") { ws.disconnectHost(host) }
      } else {
        Text(host.status).font(.callout).foregroundStyle(.secondary)
          .lineLimit(2).help(host.status)
        Button(ws.hostPreferences.accepted(host.approvalToken) ? "Reconnect" : "Connect") {
          ws.reconnectHost(host)
        }
      }
      Button(action: edit) {
        Image(systemName: "info.circle").font(.title3)
      }.buttonStyle(.plain).foregroundStyle(.secondary)
        .accessibilityLabel("Edit \(host.label)")
    }
    .padding(.vertical, 3).contentShape(Rectangle())
    .contextMenu { actions }
    .draggable(ws.hostDragPrefix + host.id) {
      Label(host.label, systemImage: host.icon).padding(8)
    }
    .dropDestination(for: String.self) { items, _ in
      guard items.count == 1,
        let other = ws.hosts.first(where: {
          $0 !== ws.local && ws.hostDragPrefix + $0.id == items[0]
        }), other !== host
      else { return false }
      ws.moveHost(other, to: host)
      return true
    } isTargeted: {
      targeted = $0
    }
    .background(RoundedRectangle(cornerRadius: 7).fill(.tint.opacity(targeted ? 0.14 : 0)))
  }
}

struct HostSaveFailure: LocalizedError {
  let message: String
  var errorDescription: String? { message }
  init(_ message: String) { self.message = message }
}

extension Workspace {
  func updateMacHosts(_ records: [Object]) {
    hostPreferences.macHosts = records
    for ws in AppPresence.shared.relatedWindows(self) where !ws.isQuick {
      ws.reconcileHosts(ws.lastLocalHosts)
      ws.refresh()
    }
  }

  func storeMacHost(_ draft: HostDraft) throws {
    var records = hostPreferences.macHosts
    let id = draft.original.text("id")
    if draft.editing {
      guard let index = records.firstIndex(where: { $0.text("id") == id }) else {
        throw HostSaveFailure("This host has changed. Reopen the host to edit it.")
      }
      records[index] = draft.record
    } else {
      var record = draft.record
      record["id"] = "mac:" + UUID().uuidString
      records.append(record)
    }
    updateMacHosts(records)
  }

  func saveHost(_ draft: HostDraft, ports: [Int]) async throws {
    guard draft.valid else { throw HostSaveFailure("Enter a valid host name and URL.") }
    if usesRex && draft.endpoints.contains(where: HostEndpoint.isLocalRex) {
      throw HostSaveFailure("Rex Server is already connected as This Mac.")
    }
    let id = draft.original.text("id")
    let current = hosts.first { $0.id == id }
    if draft.editing {
      guard let current, current.homeToken.isEmpty == draft.sourceHome.isEmpty,
        draft.sourceHome.isEmpty || draft.sourceHome == homeList.endpoint
      else { throw HostSaveFailure("The host list changed. Reopen the host to edit it.") }
    }
    guard
      !hosts.contains(where: {
        $0 !== local && $0.id != id && $0.label.caseInsensitiveCompare(draft.name) == .orderedSame
      })
    else { throw HostSaveFailure("A host named “\(draft.name)” already exists.") }
    let oldPorts = hostPreferences.ports(draft.original)
    if draft.macOnly {
      try storeMacHost(draft)
    } else if draft.editing ? !draft.sourceHome.isEmpty : homeList.remote {
      try await saveHomeHost(draft)
    } else {
      try await putLocalHost(draft)
    }

    let manager = PortForwards.shared
    for entry in manager.items
    where !entry.signIn && entry.hostID == id && entry.target.loopback && oldPorts.contains(entry.remote)
      && entry.local == entry.remote && !ports.contains(entry.remote)
    {
      manager.stop(entry)
    }
    if draft.editing { hostPreferences.setPorts([], for: draft.original) }
    hostPreferences.setPorts(ports, for: draft.record)
    if let peer = hosts.first(where: {
      $0 !== local && $0.label == draft.name && $0.endpoints == draft.endpoints
    }) {
      manager.restore(peer, ws: self)
    }
  }

  func acceptHostReply(_ msg: Object, draft: HostDraft) throws {
    if let reply = msg["payload"] as? Object {
      let saved = reply.object("host")
      // Only addresses entered here get implicit consent. Renaming an
      // imported host or editing its icon must not authorize its addresses.
      if usesRex, let endpoints = saved["endpoints"] as? [String],
        endpoints.map(HostEndpoint.normalized) == draft.endpoints,
        !draft.editing || draft.original["endpoints"] as? [String] != draft.endpoints
      {
        let token = hostPreferences.rexToken(saved.text("id"), draft.endpoints)
        guard !token.isEmpty else { return }
        hostPreferences.approve(token)
        // Another window may have processed hosts_changed before this reply.
        for ws in AppPresence.shared.relatedWindows(self) {
          if let peer = ws.hosts.first(where: { $0.rexToken == token && $0.bridge == nil }) {
            ws.connect(peer)
          }
        }
      }
      return
    }
    let reason = msg.object("error").text("message")
    guard !draft.editing, reason == "expected label and SSH host" else {
      throw HostSaveFailure(reason.nonempty ?? "Unable to save the host.")
    }
    try storeMacHost(draft)
  }

  private func putLocalHost(_ draft: HostDraft) async throws {
    guard local.connected, local.bridge != nil else {
      throw HostSaveFailure("The local server is offline.")
    }
    try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
      local.request(
        "hosts.put", ["host": draft.record], timeout: RequestTimeout.call, expired: [:]
      ) { [weak self] msg in
        do {
          guard let self else { throw CancellationError() }
          try self.acceptHostReply(msg, draft: draft)
          reply.resume()
        } catch { reply.resume(throwing: error) }
      }
    }
  }
}
