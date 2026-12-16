import AppKit

// Only catalog identifiers can reach the filesystem, never text from a terminal.
enum ProgramArtwork {
  // Tile base and glyph tint in sRGB. The glyphs themselves stay on the user's Mac.
  typealias Palette = (base: String, ink: String)
  static let sharedColors: [String: Palette] = [
    "amp": ("dfdfc1", "091c1e"), "android": ("00ab47", "ffffff"),
    "antigravity": ("f9f9f9", "000000"), "apple-container": ("767b91", "ffffff"),
    "azure": ("00cef9", "ffffff"), "bat": ("3036a4", "ffffff"), "bazel": ("4ed569", "ffffff"),
    "boundary": ("f24c53", "ffffff"), "browser": ("00c4fd", "ffffff"), "btop": ("270301", "ff5147"),
    "buck": ("bd4731", "ffffff"), "buildkite": ("00d078", "ffffff"), "bun": ("fbf0df", "14151a"),
    "caddy": ("0a374a", "ffffff"), "charm": ("8658f2", "ffffff"), "clang": ("cbf0ff", "002c38"),
    "claude-code": ("e6683d", "ffffff"), "cloudflare": ("f6821e", "ffffff"),
    "coder": ("ffffff", "000000"), "codex": ("f8f8f8", "000000"), "consul": ("e03875", "ffffff"),
    "copilot": ("fafafa", "ffffff"), "crush": ("8658f2", "ffffff"), "cua": ("c55c00", "ffffff"),
    "cursor": ("f7f7f4", "26251d"), "d2": ("f3f5ff", "245df5"), "dart": ("00bafc", "ffffff"),
    "datadog": ("8d00ff", "ffffff"), "dbcli": ("201815", "ffffff"), "delta": ("f9f5ef", "d5442c"),
    "depot": ("ebecf0", "000000"), "devin": ("fcfcfc", "000000"), "docker": ("0062ff", "ffffff"),
    "droid": ("000000", "ffffff"), "duckdb": ("fff000", "1d1d1b"), "e2b": ("000000", "ff0000"),
    "elixir": ("9243bf", "ffffff"), "emacs": ("7e55b4", "ffffff"), "expo": ("ffffff", "000000"),
    "flutter": ("5fc8f9", "ffffff"), "foundation-models": ("9bef53", "f1fff3"),
    "fx": ("111111", "ffffff"), "gemini": ("f9f9f9", "000000"), "git-butler": ("bae8e8", "000000"),
    "git-changes": ("3fba50", "ffffff"), "git": ("f0efe6", "f44d27"),
    "github": ("f9f9f9", "000000"), "gitlab": ("f62d10", "ffffff"), "gnu": ("ffffff", "000000"),
    "go": ("00afdc", "ffffff"), "goose": ("ffffff", "000000"), "gradle": ("00ccc1", "ffffff"),
    "grok": ("000000", "ffffff"), "helix": ("2c1376", "d4e3fe"), "hermes": ("f2f2f2", "0a04f2"),
    "heroku": ("7432b6", "ffffff"), "homebrew": ("ffac0b", "ffffff"), "homey": ("e83b1a", "ffffff"),
    "htop": ("2c312d", "2cc52d"), "hugging-face": ("ffd000", "562800"),
    "hunk": ("f5f1e9", "007c2a"), "ibm-bob": ("0e61fe", "ffffff"),
    "inspector": ("366fff", "ffffff"), "jj": ("00a2e5", "042652"), "julia": ("b351cc", "ffffff"),
    "junie": ("000000", "00e436"), "jupyter": ("f37626", "ffffff"), "k9s": ("1656fd", "ffffff"),
    "kakoune": ("e1785d", "ffffff"), "kimi": ("000000", "ffffff"), "kiro": ("a637fe", "ffffff"),
    "kubernetes": ("326ce5", "ffffff"), "llama": ("ffffff", "000000"), "maki": ("dce5ff", "2f1f33"),
    "mastra": ("171717", "ffffff"), "meta": ("ffffff", "0072ff"), "micro": ("2d3198", "ffffff"),
    "minimal": ("f2f2f2", "000000"), "mise": ("fffcf9", "8b2252"), "mistral": ("ff7900", "ffffff"),
    "modal": ("181818", "94f17e"), "mole": ("3b573e", "faf4e6"), "moon": ("022949", "1639d1"),
    "nano": ("430077", "ffffff"), "nanoc": ("d5cec8", "59534e"), "neovim": ("00a3d7", "ffffff"),
    "net": ("4a30dd", "ffffff"), "nextflow": ("00c49b", "ffffff"), "nix": ("4270bd", "ffffff"),
    "node": ("40873f", "ffffff"), "nomad": ("00ca8e", "ffffff"), "notion": ("ffffff", "000000"),
    "ollama": ("f9f9f9", "111111"), "omp": ("ff35c4", "ffffff"), "openclaw": ("ca0f21", "ffffff"),
    "opencode": ("333333", "f9f9f9"), "opscope": ("e8e8e8", "000000"),
    "orbstack": ("bee2ff", "000000"), "oxide": ("204d3b", "00d992"), "pack": ("4452a2", "ffffff"),
    "packer": ("02a8ef", "ffffff"), "php": ("4f5b93", "dbe1ff"), "pi": ("ece7e4", "000000"),
    "pixi": ("ffca15", "001d38"), "pnpm": ("ffa900", "ffffff"), "podman": ("cfbddd", "503e68"),
    "poolside": ("4137ff", "ffffff"), "porter": ("ffea4b", "000000"),
    "postgres": ("1a6995", "ffffff"), "prime-agent": ("151515", "ffffff"),
    "proto": ("010f1c", "ffffff"), "proton-drive": ("eb4fcc", "ffffff"),
    "proton-pass": ("efbc9d", "ffffff"), "python": ("4483b5", "ffffff"),
    "railway": ("13111d", "ffffff"), "rclone": ("48cdf6", "ffffff"), "redis": ("ff2526", "ffffff"),
    "render": ("ffffff", "000000"), "rex": ("be6dff", "ffffff"), "ruby": ("ea0000", "ffffff"),
    "rust": ("ebebeb", "000000"), "sail": ("0e41b6", "ffffff"), "sanity": ("ffffff", "000000"),
    "shell-caffeinate": ("2b2d31", "7ee787"), "shell-container": ("2b2d31", "7ee787"),
    "shell-log": ("2b2d31", "7ee787"), "shell-sleep": ("2b2d31", "7ee787"),
    "shell-top": ("2b2d31", "7ee787"), "shell": ("2b2d31", "7ee787"),
    "shopify": ("89c129", "ffffff"), "snowflake": ("259edc", "ffffff"),
    "sofka": ("11111b", "b4befe"), "sqlite": ("0082d2", "ffffff"), "stripe": ("5739ff", "ffffff"),
    "sublime": ("4b4b4b", "ff9800"), "swift": ("ff3f18", "ffffff"),
    "tailscale": ("1f1e1e", "ffffff"), "tart": ("ffcc02", "ffffff"), "task": ("00c1b0", "ffffff"),
    "terraform": ("a067da", "ffffff"), "tessl": ("ffffff", "000000"), "tilt": ("00bd00", "ffffff"),
    "turborepo": ("0080ff", "ffffff"), "unreal-engine": ("000000", "ffffff"),
    "uv": ("de5fe9", "ffffff"), "vagrant": ("3266e9", "ffffff"), "vakna": ("ff3a20", "000000"),
    "vault": ("ffcf25", "000000"), "vercel": ("111111", "ffffff"), "vim": ("19953f", "ffffff"),
    "vite-2": ("644aff", "ffffff"), "vite": ("8b3aff", "ffffff"), "waypoint": ("14c6cb", "ffffff"),
    "xcode": ("01a7ff", "ffffff"), "yazi": ("f58b37", "fff79e"), "zig": ("f7a41e", "ffffff"),
  ]
  // Newer Rex releases include programs absent from the older PNG pack.
  static let colors = sharedColors.merging([
    "aside": ("262730", "ffffff"), "crystal": ("151515", "ffffff"),
    "daytona": ("191919", "ffffff"), "kotlin": ("8456ee", "ffffff"),
    "ladybird": ("fcf8f2", "de3245"), "netlify": ("072c33", "38e7d2"),
    "nushell": ("263433", "68dbb8"), "omnigent": ("222831", "ffffff"),
    "planetscale": ("121212", "ffffff"), "pulumi": ("7034cb", "ffffff"),
    "shell-curl": ("2b2d31", "7ee787"), "shell-manual": ("2b2d31", "7ee787"),
    "typst": ("17444c", "51e4ef"),
  ]) { existing, _ in existing }
  static let catalog = Set(colors.keys)

  private static let resourceNames = [
    "claude-code": "claude", "delta": "zed-delta", "foundation-models": "fm",
    "git-butler": "butler", "git-changes": "gitchanges", "helix": "hx", "homebrew": "brew",
    "kubernetes": "kube", "llama": "llama-cpp", "net": "dotnet", "poolside": "poolside-icon",
    "shell": "terminal", "shell-caffeinate": "caffeinate", "shell-log": "log",
    "shell-sleep": "sleep", "shell-top": "top", "vite-2": "vite-plus",
  ]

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
      "shell-curl": "curl", "shell-manual": "man", "nushell": "nu", "kotlin": "kotlinc",
      "planetscale": "pscale", "netlify": "netlify-cli", "shell-sleep": "sleep", "shell-caffeinate": "caffeinate",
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
  ).first?.appendingPathComponent("Saurus/Program Icons", isDirectory: true)
  // These are resource-only bundles. Resolve images by catalog name without
  // launching Rex, loading executable code or fetching anything over the network.
  @MainActor private static let resources: Bundle? = {
    var sources = [URL]()
    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex") {
      sources.append(app.appendingPathComponent(
        "Contents/Resources/SuperBlockIcons_SuperBlockIcons.bundle"))
    }
    if let directory, let files = try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    {
      sources += files.filter { $0.lastPathComponent.hasPrefix("Rex-") && $0.pathExtension == "bundle" }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
    }
    for url in sources {
      if let bundle = Bundle(url: url), bundle.bundleIdentifier == "superblockicons.SuperBlockIcons.resources",
        bundle.executableURL == nil, bundle.image(forResource: "block-glyph-terminal") != nil
      {
        return bundle
      }
    }
    return nil
  }()

  static let markSize: CGFloat = 10

  @MainActor static func nativeGlyph(_ slug: String, silhouette: Bool = false) -> NSImage? {
    guard catalog.contains(slug), let resources else { return nil }
    let name = (silhouette ? "block-silhouette-" : "block-glyph-") + (resourceNames[slug] ?? slug)
    if let image = cache[name] { return image }
    guard !absent.contains(name) else { return nil }
    guard let image = resources.image(forResource: name), image.isValid else {
      absent.insert(name)
      return nil
    }
    // Use the original vector at tab size. Some bundled bitmaps are 1400
    // pixels wide and lose small strokes when reduced to a 20-pixel mark.
    let vectors = image.representations.filter { $0.pixelsWide == 0 && $0.pixelsHigh == 0 }
    let glyph: NSImage
    if vectors.isEmpty {
      glyph = image
    } else {
      let scale = markSize / max(image.size.width, image.size.height)
      glyph = NSImage(size: NSSize(width: image.size.width * scale, height: image.size.height * scale))
      glyph.addRepresentations(vectors)
    }
    cache[name] = glyph
    return glyph
  }

  @MainActor private static var cache = [String: NSImage]()
  @MainActor private static var absent = Set<String>()

  @MainActor static func image(_ slug: String, glyph: Bool = false) -> NSImage? {
    if glyph, let native = nativeGlyph(slug) { return native }
    guard catalog.contains(slug), let directory else { return nil }
    let path = "rex-rune/" + (glyph ? "glyphs/" : "tiles/") + slug + ".png"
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
