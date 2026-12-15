import AppKit

// Only catalog identifiers can reach the filesystem, never text from a terminal.
enum ProgramArtwork {
  static let catalog = Set(
    """
    amp android antigravity apple-container azure bat bazel boundary browser btop buck
    buildkite bun caddy charm clang claude-code cloudflare coder codex consul copilot crush cua
    cursor d2 dart datadog dbcli delta depot devin docker droid duckdb e2b elixir emacs expo
    flutter foundation-models fx gemini git-butler git-changes git github gitlab gnu go goose
    gradle grok helix hermes heroku homebrew homey htop hugging-face hunk ibm-bob inspector jj
    julia junie jupyter k9s kakoune kimi kiro kubernetes llama maki mastra meta micro minimal
    mise mistral modal mole moon nano nanoc neovim net nextflow nix node nomad notion ollama
    omp openclaw opencode opscope orbstack oxide pack packer php pi pixi pnpm podman poolside
    porter postgres prime-agent proto proton-drive proton-pass python railway rclone redis
    render rex ruby rust sail sanity shell-caffeinate shell-container shell-log shell-sleep
    shell-top shell shopify snowflake sofka sqlite stripe sublime swift tailscale tart task
    terraform tessl tilt turborepo unreal-engine uv vagrant vakna vault vercel vim vite-2 vite
    waypoint xcode yazi zig
    """.split(whereSeparator: \.isWhitespace).map(String.init))

  private static let aliases: [String: String] = {
    var result = [String: String]()
    let commands = [
      "claude-code": "claude anthropic-claude claude-code-cli",
      "codex": "chatgpt openai-codex codex-cli", "pi": "π pi-coding-agent",
      "antigravity": "agy antigravity-cli", "cursor": "agent cursor-agent",
      "gemini": "gemini-cli google-gemini", "copilot": "github-copilot gh-copilot",
      "kiro": "kiro-cli", "opencode": "opencode-ai", "mistral": "vibe vibe-rs",
      "llama": "llama-cli llama-server llamafile", "hugging-face": "hf huggingface-cli",
      "ibm-bob": "bob", "mastra": "mastracode", "cua": "lume", "poolside": "pool",
      "grok": "grok-build", "shell-top": "top atop gtop gotop btm glances nvtop",
      "shell-log": "tail head log lnav journalctl", "shell-container": "distrobox toolbox",
      "shell-sleep": "sleep", "shell-caffeinate": "caffeinate",
      "neovim": "nvim nvim-qt neovide", "vim": "vi view vimdiff gvim mvim",
      "emacs": "emacsclient", "helix": "hx", "kakoune": "kak", "nano": "pico",
      "sublime": "subl sublime-text", "git-changes": "lazygit gitui tig tuicr",
      "git-butler": "but gitbutler", "jj": "jjui lazyjj", "github": "gh",
      "gitlab": "glab glab-tui duo", "docker": "docker-compose lazydocker",
      "podman": "podman-compose", "apple-container": "container",
      "kubernetes": "kubectl kubectx kubens helm minikube k8s", "orbstack": "orb orbctl",
      "node": "nodejs npm npx nodemon tsx ts-node yarn", "bun": "bunx", "pnpm": "pnpx",
      "python": "ipython pip pytest py uvicorn", "uv": "uvx", "rust": "rustc rustup cargo",
      "ruby": "irb bundle bundler rails rake gem", "php": "artisan composer",
      "swift": "swiftc swift-frontend", "xcode": "xcodebuild xcrun xcbuild",
      "clang": "clang++ gcc g++ cc", "elixir": "iex mix elixirc", "net": "dotnet .net",
      "go": "gopls gofmt", "postgres": "psql postgres-cli pgcli", "redis": "redis-cli redis-server",
      "sqlite": "sqlite3 litecli", "dbcli": "mycli", "homebrew": "brew", "cloudflare": "wrangler",
      "vercel": "vc", "turborepo": "turbo", "terraform": "tf", "nix": "nix-shell nix-env",
    ]
    for (slug, names) in commands {
      for name in names.split(separator: " ") { result[String(name)] = slug }
    }
    return result
  }()

  private static func key(_ input: String) -> String? {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: "_", with: "-")
    guard !value.isEmpty else { return nil }
    let full = value.replacingOccurrences(of: " ", with: "-")
    if catalog.contains(full) { return full }
    if let name = aliases[full] { return name }
    var command =
      value.split(whereSeparator: \.isWhitespace).first?.split(separator: "/").last
      .map(String.init) ?? ""
    for suffix in [".exe", ".mjs", ".cjs", ".js", ".py", ".sh"] where command.hasSuffix(suffix) {
      command.removeLast(suffix.count)
    }
    if catalog.contains(command) { return command }
    if let name = aliases[command] { return name }
    for prefix in ["python", "ipython", "pip", "ruby", "node", "php", "bun"] where command.hasPrefix(prefix) {
      let version = command.dropFirst(prefix.count)
      if version.allSatisfy({ $0.isNumber || $0 == "." }) { return aliases[prefix] ?? prefix }
    }
    if command.hasPrefix("codex-aarch64-") || command.hasPrefix("codex-x86-64-") { return "codex" }
    if command.hasPrefix("kubectl-") { return "kubernetes" }
    return nil
  }

  // Reports from a nested agent still count for progress and unread state.
  // Keep the terminal owner's program and OSC title for the tab itself.
  static func identity(_ data: Object) -> (program: String, icon: String, title: String) {
    let foreground = data.object("foreground")
    let process = foreground.text("name").nonempty ?? data.text("program")
    let command = (process as NSString).lastPathComponent.lowercased()
    let owner = ["neovim", "vim", "emacs"].contains(key(command) ?? "")
      || ["tmux", "screen", "zellij"].contains(
        String(command.prefix { $0 != ":" && !$0.isWhitespace }))
    if owner {
      return (process, key(command) ?? "shell", data.text("title"))
    }
    let app = data.text("app")
    let icon = slug(program: process, app: app, foreground: foreground)
    let title = data.text("status_title").nonempty ?? data.text("title")
    let script = (foreground.text("script") as NSString).lastPathComponent
    if app.isEmpty, !script.isEmpty,
      ["python", "node", "bun", "ruby", "php"].contains(key(command) ?? "")
    {
      // Packaged CLIs share names such as cli.js. Prefer the package
      // identity in that case, and the actual filename for ordinary scripts.
      let name = ["pi", "codex", "claude-code", "gemini", "copilot", "opencode"].contains(icon)
        ? (icon == "claude-code" ? "claude" : icon) : script
      return (name, icon, title)
    }
    return (app.nonempty ?? process, icon, title)
  }

  static func slug(program: String, app: String = "", foreground: Object = [:]) -> String {
    if let explicit = key(app) { return explicit }
    let script = foreground.text("script").lowercased()
    if !script.isEmpty {
      // Node-based CLIs often share the basename cli.js.
      for component in script.split(separator: "/").reversed() {
        if ["pi-coding-agent", "claude-code", "codex", "gemini-cli", "copilot", "opencode-ai"]
          .contains(component)
        {
          return key(String(component)) ?? "shell"
        }
        if component == "node_modules" { break }
      }
      if let name = key((script as NSString).lastPathComponent) { return name }
    }
    let process = foreground.text("name").nonempty ?? program
    let invoked = foreground.text("invoked_path")
    if let name = key(invoked.nonempty ?? foreground.text("executable")) { return name }
    if foreground.text("path").contains("/claude/versions/") { return "claude-code" }
    return key(process) ?? "shell"
  }

  @MainActor private static let directory = FileManager.default.urls(
    for: .applicationSupportDirectory, in: .userDomainMask
  ).first?.appendingPathComponent("Saurus/Program Icons/rex-rune", isDirectory: true)
  @MainActor private static var cache = [String: NSImage]()
  @MainActor private static var absent = Set<String>()

  @MainActor static func image(_ slug: String, glyph: Bool = false) -> NSImage? {
    guard catalog.contains(slug), let directory else { return nil }
    let path = (glyph ? "glyphs/" : "tiles/") + slug + ".png"
    if let image = cache[path] { return image }
    guard !absent.contains(path) else { return nil }
    guard let image = NSImage(contentsOf: directory.appendingPathComponent(path)), image.isValid
    else {
      absent.insert(path)
      return nil
    }
    cache[path] = image
    return image
  }
}

extension Host {
  func icon(for block: Block) -> String {
    // Older servers can retain an agent's last report after its process exits.
    // Prefer the current executable, except when the report identifies a runtime.
    guard let slug = legacyIcons[block.id] else { return block.iconName }
    if ["node", "bun", "python", "ruby", "php"].contains(slug), !block.app.isEmpty,
      block.iconName != "shell"
    {
      return block.iconName
    }
    return slug
  }
}

extension Workspace {
  // Older Saurus daemons predate process notifications. Keep their PTYs alive
  // during a desktop upgrade. Never queue an unbounded backlog on a slow link.
  func followLegacyPrograms(_ host: Host) {
    guard host.bridge != nil, host.legacyProbe == nil else { return }
    host.legacyProbe = Task { @MainActor [weak self, weak host] in
      var cursor = 0
      var inflight = [String: String]()
      while !Task.isCancelled {
        guard let self, let host, host.connected, let bridge = host.bridge else { return }
        let panes = host.sessions.flatMap(\.tabs).flatMap(\.blocks).filter {
          !$0.plugin && !$0.onboarding && !$0.exited && !host.closingBlocks.contains($0.id)
        }
        let live = Set(panes.map(\.id))
        host.legacyIcons = host.legacyIcons.filter { live.contains($0.key) }
        inflight = inflight.filter { host.routes[$0.value] != nil }
        for _ in 0..<min(12, panes.count) {
          if inflight.count >= 12 { break }
          let pane = panes[cursor % panes.count]
          cursor = (cursor + 1) % panes.count
          let id = pane.id
          guard inflight[id] == nil else { continue }
          let token = "icon-probe:" + UUID().uuidString
          inflight[id] = token
          host.routes[token] = { [weak self, weak host] response in
            guard let host, response["error"] == nil, host.hasPane(id) else { return }
            let fg = response.object("payload").object("foreground")
            let name = fg.isEmpty ? nil : ProgramArtwork.slug(program: pane.program, foreground: fg)
            if name != host.legacyIcons[id] {
              host.legacyIcons[id] = name
              self?.objectWillChange.send()
            }
          }
          bridge.send(
            "block.method",
            [
              "method": "process", "args": Object(), "block_id": id,
              "session_id": pane.session,
            ], id: token)
        }
        try? await Task.sleep(for: .milliseconds(850))
      }
    }
  }
}
