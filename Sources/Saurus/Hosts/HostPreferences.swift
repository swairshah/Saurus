import AppKit
import CryptoKit
import SwiftUI

// These choices belong to the Mac. Editing them leaves the server's shared records alone.
struct HostPreferences {
  private let defaults: UserDefaults
  let localServer: LocalServer
  init(_ defaults: UserDefaults = .standard, localServer: LocalServer = .saurus) {
    self.defaults = defaults
    self.localServer = localServer
  }
  private var workspaceProfile: String { localServer == .rex ? HostEndpoint.localRex : profile }
  var lastWindow: WindowTarget? {
    guard let saved = defaults.stringArray(forKey: "lastWorkspace." + workspaceProfile), saved.count == 3,
      !saved[0].isEmpty, !saved[1].isEmpty else { return nil }
    return WindowTarget(id: UUID(), host: saved[0], tab: saved[2], session: saved[1])
  }
  func rememberWindow(_ target: WindowTarget) {
    guard let session = target.session else { return }
    defaults.set([target.host, session, target.tab], forKey: "lastWorkspace." + workspaceProfile)
  }

  // Supply only attachment hints at bootstrap. The server returns the
  // authoritative directory, layouts, focus and labels on every launch.
  private struct Directory: Codable {
    let host, endpoint: Data
    let sessions: [String]
  }
  private var directories: [Directory] {
    get {
      guard let data = defaults.data(forKey: "recentSessionIDs") else { return [] }
      return Log.decode([Directory].self, from: data, "recent session IDs", Log.hosts) ?? []
    }
    nonmutating set {
      defaults.set(Log.encode(newValue, "recent session IDs", Log.hosts), forKey: "recentSessionIDs")
    }
  }
  private func fingerprint(_ components: String...) -> Data {
    Data(SHA256.hash(data: Data(components.joined(separator: "\u{0}").utf8)))
  }
  @MainActor func sessionHints(for host: Host) -> [String] {
    let id = fingerprint(workspaceProfile, host.id, host.homeToken)
    guard let entry = directories.first(where: { $0.host == id }),
      entry.endpoint == fingerprint(host.activeAddress) else { return [] }
    return entry.sessions
  }
  @MainActor func rememberSessions(_ sessions: [String], for host: Host) {
    let id = fingerprint(workspaceProfile, host.id, host.homeToken)
    var entries = directories
    let index = entries.firstIndex { $0.host == id }
    let ids = sessions.prefix(128).filter {
      $0.hasPrefix("session:") && UUID(uuidString: String($0.dropFirst(8))) != nil
    }
    if ids.count > 1 {
      let endpoint = fingerprint(host.activeAddress)
      if let index, entries[index].endpoint == endpoint, entries[index].sessions == ids { return }
      if let index { entries.remove(at: index) }
      entries.insert(Directory(host: id, endpoint: endpoint, sessions: Array(ids)), at: 0)
      directories = Array(entries.prefix(16))
    } else if let index {
      entries.remove(at: index)
      directories = entries
    }
  }
  // This belongs to the Mac app, not a particular server. Two windows can
  // connect together, and a server can already have another client's guide.
  @MainActor func beginFirstWorkspace() -> Bool {
    guard !defaults.bool(forKey: "didOpenWorkspace") else { return false }
    defaults.set(true, forKey: "didOpenWorkspace")
    // Earlier builds already saved the selected tab when a window became key.
    return lastWindow == nil
  }
  var sidebarFilter: SidebarHostFilter {
    guard let data = defaults.data(forKey: "sidebarHostFilter"),
      let choice = Log.decode(SidebarHostFilter.self, from: data, "sidebar host filter", Log.hosts)
    else { return .all }
    if case .only(let ids) = choice, ids.isEmpty { return .all }
    return choice
  }

  func setSidebarFilter(_ filter: SidebarHostFilter) {
    defaults.set(Log.encode(filter, "sidebar host filter", Log.hosts), forKey: "sidebarHostFilter")
  }

  var order: [String] { defaults.stringArray(forKey: "remoteHostOrder") ?? [] }
  var paused: Set<String> { Set(defaults.stringArray(forKey: "pausedHosts") ?? []) }

  // A host from Rex's address book may have been added by another client.
  // Bind consent to the entire fallback list, independent of cosmetic edits.
  func rexToken(_ id: String, _ endpoints: [String]) -> String {
    guard localServer == .rex, id.hasPrefix("host:") else { return "" }
    return fingerprint("rex", workspaceProfile, id, endpoints.joined(separator: "\u{0}"))
      .base64EncodedString()
  }

  // A shortcut can include arguments from init.lua. Scope permission to the
  // specific host and fallback addresses the user chose, including its profile.
  @MainActor private func shortcutKey(_ host: Host) -> String {
    let endpoints = host.endpoints.map(HostEndpoint.normalized).joined(separator: "\n")
    return "hostLuaKeys." + fingerprint(workspaceProfile, host.id, host.homeToken, endpoints)
      .base64EncodedString()
  }

  @MainActor func hostShortcuts(_ host: Host) -> Set<String> {
    Set(defaults.stringArray(forKey: shortcutKey(host)) ?? [])
  }

  @MainActor func setHostShortcuts(_ names: Set<String>, for host: Host) {
    let key = shortcutKey(host)
    if names.isEmpty { defaults.removeObject(forKey: key) }
    else { defaults.set(names.sorted(), forKey: key) }
  }

  func accepted(_ token: String) -> Bool {
    token.isEmpty || defaults.bool(forKey: "hostApproval." + token)
  }
  func approve(_ token: String) {
    if !token.isEmpty { defaults.set(true, forKey: "hostApproval." + token) }
  }
  func pause(_ id: String, _ value: Bool) {
    guard id != "local" else { return }
    var saved = paused
    if value { saved.insert(id) } else { saved.remove(id) }
    defaults.set(saved.sorted(), forKey: "pausedHosts")
  }

  @MainActor func sorted(_ hosts: [Host]) -> [Host] {
    var rank = [String: Int]()
    for id in order { rank[id] = rank.count }
    // Swift's stable sort keeps the server order for newly discovered hosts.
    rank["local"] = -1
    return hosts.sorted { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
  }

  @discardableResult
  func move(_ id: String, to target: String, in current: [String]) -> Bool {
    var ids = current.filter { $0 != "local" }
    guard let old = ids.firstIndex(of: id), let destination = ids.firstIndex(of: target),
      old != destination
    else { return false }
    ids.remove(at: old)
    ids.insert(id, at: destination)
    defaults.set(ids, forKey: "remoteHostOrder")
    return true
  }
}

// Older Saurus servers have a flat, SSH-only address book. Retain the complete
// record on this Mac when that exact server rejects a new structured entry.
extension HostPreferences {
  private var profile: String {
    let env = ProcessInfo.processInfo.environment
    return env["SAURUS_SOCKET"] ?? env["SAURUS_HOME"] ?? "default"
  }
  var mutedTabs: [String: Set<String>] {
    let stored = defaults.dictionary(forKey: "mutedTabs." + workspaceProfile) as? [String: [String]]
    return (stored ?? [:]).mapValues(Set.init)
  }
  func saveMutedTabs(_ tabs: [String: Set<String>]) {
    defaults.set(tabs.mapValues { $0.sorted() }, forKey: "mutedTabs." + workspaceProfile)
  }

  var macHosts: [Object] {
    get { defaults.array(forKey: "macHosts." + profile) as? [Object] ?? [] }
    nonmutating set { defaults.set(newValue, forKey: "macHosts." + profile) }
  }
  var macRows: [Object] {
    macHosts.compactMap { record in
      guard let endpoints = record["endpoints"] as? [String], let first = endpoints.first else {
        return nil
      }
      return [
        "host_id": record.text("id"), "label": record.text("label"),
        "endpoints": endpoints, "address": first, "record": record,
      ]
    }
  }

  // Forward rules are local consent. A remote directory cannot supply them
  // or redirect an existing rule to a different list of destinations.
  private func portsKey(_ record: Object) -> String {
    let endpoints = (record["endpoints"] as? [String] ?? []).map(HostEndpoint.normalized)
    return "hostPorts." + ([profile, record.text("label")] + endpoints).joined(separator: "\n")
  }
  func ports(_ record: Object) -> [Int] {
    defaults.array(forKey: portsKey(record)) as? [Int] ?? []
  }
  func setPorts(_ ports: [Int], for record: Object) {
    if ports.isEmpty {
      defaults.removeObject(forKey: portsKey(record))
    } else {
      defaults.set(ports, forKey: portsKey(record))
    }
  }
}
