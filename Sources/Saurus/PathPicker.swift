import SwiftUI

extension Host {
  // Route errors to the picker or preview that requested the listing.
  // A timeout or disconnect must also complete a pending lookup.
  func listDirectory(
    session: String, block: String, path: String, prefix: String, files: Bool,
    deadline: DispatchTime, completion: @escaping (Object) -> Void
  ) {
    guard connected, hasPane(block), let bridge, deadline > .now() else {
      completion([:])
      return
    }
    let token = UUID().uuidString
    routes[token] = { completion($0.object("payload")) }
    let args: Object = ["path": path, "prefix": prefix, "files": files, "limit": 2000]
    bridge.send(
      "block.method",
      ["session_id": session, "block_id": block, "method": "list_dir", "args": args], id: token)
    DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
      self?.routes.removeValue(forKey: token)?([:])
    }
  }
}

struct BrowserPath: Identifiable, Hashable, Codable {
  var id: String { path }
  var path: String
  var directory: Bool
  var title: String { (path as NSString).lastPathComponent + (directory && path != "/" ? "/" : "") }
  static func query(_ raw: String) -> (String, String) {
    if raw == "~" { return ("~", "") }
    guard let slash = raw.lastIndex(of: "/") else { return ("", raw) }
    return (
      slash == raw.startIndex ? "/" : String(raw[..<slash]), String(raw[raw.index(after: slash)...])
    )
  }
  static func quoted(_ value: String) -> String? {
    guard !value.isEmpty, value.rangeOfCharacter(from: .controlCharacters) == nil else {
      return nil
    }
    return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
  static func entries(_ result: Object, includeHidden: Bool) -> [BrowserPath] {
    let dir = result.text("path")
    guard !dir.isEmpty, result.text("status") == "ok" else { return [] }
    return result.rows("entries").compactMap { item -> BrowserPath? in
      let name = item.text("name")
      guard quoted(name) != nil, !name.contains("/"), name != ".", name != "..",
        includeHidden || !name.hasPrefix(".")
      else { return nil }
      let path = dir + (dir.hasSuffix("/") ? "" : "/") + name
      return BrowserPath(path: path, directory: item["file"] as? Bool != true)
    }.sorted { a, b in
      if a.directory != b.directory { return a.directory }
      return a.path.localizedStandardCompare(b.path) == .orderedAscending
    }
  }
}

@MainActor
final class PathPicker: ObservableObject {
  weak var ws: Workspace?
  let host: Host
  let block: String
  let session: String
  let inserting: Bool
  let key: String
  var request = UUID()
  @Published var query = ""
  @Published var folder = ""
  @Published var options = [BrowserPath]()
  @Published var selected = 0
  @Published var note = ""
  @Published var hidden = false
  var recents: [BrowserPath] {
    get {
      guard ws?.enabled("terminal.path_browser.recent_paths") == true,
        let data = UserDefaults.standard.data(forKey: key)
      else { return [] }
      return (try? JSONDecoder().decode([BrowserPath].self, from: data)) ?? []
    }
    set {
      if ws?.enabled("terminal.path_browser.recent_paths") == true {
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(newValue.prefix(6))), forKey: key)
      }
    }
  }
  init(_ ws: Workspace, inserting: Bool, block: String) {
    self.ws = ws
    host = ws.host
    self.block = block
    session = ws.host.session?.id ?? ""
    self.inserting = inserting
    key = "recentPaths." + host.id + "." + host.address
  }
  func browse(_ path: String) {
    query = path + (path.hasSuffix("/") ? "" : "/")
    refresh()
  }
  func refresh() {
    let token = UUID()
    request = token
    let (directory, prefix) = BrowserPath.query(query)
    note = "Loading…"
    folder = ""
    options = []
    selected = 0
    host.terminal(
      "list_dir", ["path": directory, "prefix": prefix, "files": inserting, "limit": 500],
      block: block
    ) { [weak self] data in
      guard let self, self.request == token else { return }
      guard data.text("status") == "ok" else {
        self.note =
          [
            "denied": "Permission denied", "not_dir": "Not a directory",
            "missing": "Directory not found",
          ][data.text("status")] ?? "Could not read directory"
        return
      }
      self.folder = data.text("path")
      var results = BrowserPath.entries(data, includeHidden: self.hidden || prefix.hasPrefix("."))
      if self.query.isEmpty && self.inserting {
        let recent = self.recents
        let seen = Set(recent.map(\.path))
        results = recent + results.filter { !seen.contains($0.path) }
      }
      self.options = results
      self.note =
        data["truncated"] as? Bool == true
        ? "Type more to narrow the results" : (results.isEmpty ? "No matches" : "")
    }
  }
  func step(_ delta: Int) { selected = max(0, min(options.count - 1, selected + delta)) }
  func enter(_ index: Int? = nil) {
    let i = index ?? selected
    guard options.indices.contains(i) else { return }
    let value = options[i]
    if value.directory { browse(value.path) } else { accept(value) }
  }
  func parent() {
    guard !folder.isEmpty else { return }
    browse((folder as NSString).deletingLastPathComponent)
  }
  func accept(_ value: BrowserPath, newTab: Bool = false) {
    guard let ws, ws.host === host, ws.block?.id == block,
      let quoted = BrowserPath.quoted(value.path), value.path.hasPrefix("/"),
      let s = host.sessions.first(where: { $0.id == session })
    else {
      note = "The original pane is no longer selected."
      return
    }
    if inserting && !newTab {
      recents = [value] + recents.filter { $0.path != value.path }
    }
    ws.dismiss(cancel: false)
    if newTab {
      ws.newTab(host, s, cwd: value.path)
    } else {
      host.terminal("write", ["data": inserting ? quoted : "cd -- " + quoted + "\r"], block: block)
    }
  }
  func current(newTab: Bool = false) {
    guard !folder.isEmpty else { return }
    accept(BrowserPath(path: folder, directory: true), newTab: newTab)
  }
}

struct PathBrowserView: View {
  @ObservedObject var model: PathPicker
  let card: ListCardBounds
  var body: some View {
    ZStack(alignment: .top) {
      Color.black.opacity(0.22).allowsHitTesting(false)
      VStack(spacing: 0) {
        HStack {
          Text(model.inserting ? "Insert Path" : "Go to Directory").fontWeight(.semibold)
          Spacer()
          Text(model.host.label).foregroundStyle(.secondary)
          IconButton(model.hidden ? "eye.slash" : "eye", "Toggle hidden files") {
            model.hidden.toggle()
            model.refresh()
          }
        }.padding(.horizontal, 15).padding(.top, 10)
        HStack(spacing: 10) {
          Image(systemName: "folder").foregroundStyle(.secondary)
          SearchInput(
            text: Binding(
              get: { model.query },
              set: {
                model.query = $0
                model.refresh()
              }),
            placeholder: "Filter or type a path…", submit: { model.enter() },
            step: { model.step($0) }
          )
          .frame(height: 25)
        }.padding(.horizontal, 16).frame(height: 45)
        Divider()
        HStack {
          IconButton("arrow.up", "Parent directory") { model.parent() }
          Text(model.folder).font(.system(size: 12, design: .monospaced)).lineLimit(1)
            .truncationMode(.middle)
          Spacer()
          IconButton("house", "Home directory") { model.browse("~") }
        }.padding(.horizontal, 12).frame(height: 36)
        ScrollViewReader { scroll in
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(Array(model.options.enumerated()), id: \.element.id) { i, path in
                HStack {
                  Image(systemName: path.directory ? "folder.fill" : "doc")
                    .foregroundStyle(path.directory ? Color.cyan : .secondary).frame(width: 21)
                  Text(path.title).lineLimit(1)
                  Spacer()
                  if !path.path.hasPrefix(model.folder == "/" ? "/" : model.folder + "/") {
                    Text(path.path).lineLimit(1).truncationMode(.middle).font(.caption)
                      .foregroundStyle(.secondary)
                  }
                  if path.directory {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                  }
                }.padding(.horizontal, 10).frame(height: 31)
                  .background(
                    .primary.opacity(i == model.selected ? 0.14 : 0),
                    in: RoundedRectangle(cornerRadius: 7)
                  )
                  .contentShape(Rectangle()).onTapGesture { model.enter(i) }.id(path.id).help(
                    path.path)
              }
              if !model.note.isEmpty { Text(model.note).foregroundStyle(.secondary).padding() }
            }.padding(.horizontal, 7)
          }.frame(maxHeight: 293).onChange(of: model.selected) { _, i in
            if model.options.indices.contains(i) { scroll.scrollTo(model.options[i].id) }
          }
        }
        Divider()
        HStack {
          Button("Cancel") { model.ws?.dismiss() }
          Spacer()
          if !model.inserting {
            Button("Open in New Tab") { model.current(newTab: true) }.disabled(model.folder.isEmpty)
          }
          Button(model.inserting ? "Insert Folder" : "Go Here") { model.current() }
            .buttonStyle(.borderedProminent).disabled(model.folder.isEmpty)
        }.padding(12)
      }.frame(maxWidth: 580)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 17))
        .background(ListCardAnchor(card: card))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(.primary.opacity(0.18), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.32), radius: 32, y: 10)
        .padding(.horizontal, 24).padding(.top, 68).padding(.bottom, 12)
    }.onAppear { model.refresh() }
  }
}
