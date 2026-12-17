import SwiftUI

// Rex stores shapes in the catalog. Backgrounds and foreground masks are
// painted separately. Keep these styles independent of the terminal palette.
enum ProgramTilePaint {
  private static func linear(
    _ colors: [String], _ start: UnitPoint = .top, _ end: UnitPoint = .bottom
  ) -> AnyShapeStyle {
    AnyShapeStyle(LinearGradient(
      colors: colors.map { Color(terminalHex: $0) }, startPoint: start, endPoint: end))
  }

  private static func mesh(_ colors: [String]) -> AnyShapeStyle {
    AnyShapeStyle(MeshGradient(
      width: 3, height: 3,
      points: [[0, 0], [0.5, 0], [1, 0], [0, 0.45], [0.5, 0.45], [1, 0.45],
               [0, 1], [0.5, 1], [1, 1]],
      colors: colors.map { Color(terminalHex: $0) }))
  }

  static let backgrounds: [String: AnyShapeStyle] = [
    "azure": linear(["00cef9", "00aef0", "0095e5"], .leading, .trailing),
    "browser": linear(["00c4fc", "00a0ff", "016dff"]),
    "buck": linear(["bd4731", "ed681e", "ff9000"]),
    "charm": linear(["ae52ef", "735bf2", "5c96f9"]),
    "crush": linear(["ae52ef", "735bf2", "5c96f9"]),
    "foundation-models": linear(["9bef53", "00dea9", "0393db"]),
    "gitlab": linear(["f62d10", "ff4b00", "ff9e00"]),
    "gradle": linear(["00ccc1", "009ec8"], .trailing, .leading),
    "homey": mesh(["ef5917", "f2a215", "c48123", "f43938", "b6c78b", "c66959",
                   "ef3c67", "ac5a92", "d64638"]),
    "ibm-bob": linear(["0e61fe", "4f56ff", "893ffc"], .topLeading, .bottomTrailing),
    "julia": linear(["8f6a97", "b84cb0", "b351cc"]),
    "maki": linear(["dce5ff", "f0dbf5", "fcd5dd"]),
    "minimal": linear(["e7f2f2", "f6e8e0", "f2f1e8"], .leading, .trailing),
    "mistral": linear(["ffd600", "ff7900", "f60000"]),
    "net": linear(["7817ed", "4a30dd"]),
    "nix": linear(["61b8e5", "4270bd"]),
    "omp": linear(["ff35c4", "6686ff", "00dbe9"], .topLeading, .bottomTrailing),
    "openclaw": linear(["ca0f21", "f5664b"], .bottomTrailing, .topLeading),
    "orbstack": linear(["bee2ff", "abbafe"]),
    "pack": linear(["4452a2", "773f94", "8c2683"], .topLeading, .bottomTrailing),
    "proton-drive": linear(["eb4fcc", "a249f5", "6c4afd"], .bottomLeading, .topTrailing),
    "proton-pass": linear(["efbc9d", "e974aa", "704bff"], .bottomLeading, .topTrailing),
    "rex": AnyShapeStyle(RadialGradient(
      colors: ["ffff33", "ff8c00", "fc5d94", "d167ec", "5fe4ff"].map { Color(terminalHex: $0) },
      center: .topTrailing, startRadius: 0, endRadius: 22)),
    "tart": linear(["ffcc02", "fea800"]),
    "turborepo": linear(["ff005f", "a350ff", "0080ff"], .bottomLeading, .topTrailing),
    "vite-2": linear(["644aff", "3c96f4", "56b0e6"], .topLeading, .bottomTrailing),
    "vite": linear(["8b3aff", "7175fc"], .topLeading, .bottomTrailing),
    "xcode": linear(["01a7ff", "0690ff", "2674ff"]),
  ]

  static let foregrounds: [String: AnyShapeStyle] = [
    "antigravity": mesh(["abce00", "fc9400", "ff3c2e", "00c183", "487bec", "be43cc",
                         "2887ff", "2e80ff", "2887ff"]),
    "caddy": linear(["00f857", "00e9b6", "00c9dd"]),
    "copilot": linear(["dbb0ff", "6466ff", "0747ff"], .topLeading, .bottomTrailing),
    "gemini": mesh(["fabb05", "ea4335", "4285f4", "fabb05", "3285ef", "4285f4",
                    "34a853", "34a853", "4285f4"]),
    "moon": linear(["68d3e8", "69c3ff", "fb6bfa"], .bottomLeading, .topTrailing),
    "orbstack": linear(["aa39d0", "765bdf", "a63acd"]),
    "proto": linear(["9a72ff", "fe71ff"], .topTrailing, .bottomLeading),
    "tart": linear(["bb301f", "df6f1b"]),
  ]

  static let silhouettes = ["modal": "009600", "moon": "1639d1", "podman": "ffffff", "porter": "ffffff"]
}
