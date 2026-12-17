// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Pass SwiftPM’s selected SDK through to clang on the final link. Without
// it, some drivers record the deployment target as the SDK and AppKit
// uses legacy window geometry in `swift run`.
let appKitLinkerFlags: [String] = ProcessInfo.processInfo.environment["SDKROOT"].map {
  ["-Xclang-linker", "-isysroot", "-Xclang-linker", $0]
} ?? []

let package = Package(
  name: "Saurus",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
    .package(
      url: "https://github.com/Lakr233/libghostty-spm.git",
      revision: "b18e91f82e56824adbea4c8c924a0291fd251b29")
  ],
  targets: [
    // The renderer walks every incoming terminal byte on the main thread.
    // Optimize that small loop in Saurus Dev while retaining normal debugging
    // for AppKit, keyboard handling, the server bridge and the test suite.
    .target(
      name: "TerminalStream",
      swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
    .executableTarget(
      name: "Saurus",
      dependencies: [
        "TerminalStream",
        .product(name: "Sparkle", package: "Sparkle"),
        .product(name: "GhosttyTerminal", package: "libghostty-spm"),
        .product(name: "GhosttyTheme", package: "libghostty-spm"),
      ], resources: [.copy("ColorSchemes.json"), .copy("ActionSearch.json"), .copy("Success.wav"), .copy("X11Colors.txt")],
      swiftSettings: [.swiftLanguageMode(.v5)],
      linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"] + appKitLinkerFlags)]),
    .testTarget(name: "SaurusTests", dependencies: ["Saurus", "TerminalStream"], path: "Tests"),
  ]
)
