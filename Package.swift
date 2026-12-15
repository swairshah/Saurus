// swift-tools-version: 6.2
import PackageDescription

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
    .executableTarget(
      name: "Saurus",
      dependencies: [
        .product(name: "Sparkle", package: "Sparkle"),
        .product(name: "GhosttyTerminal", package: "libghostty-spm"),
        .product(name: "GhosttyTheme", package: "libghostty-spm"),
      ], resources: [.copy("ColorSchemes.json")], swiftSettings: [.swiftLanguageMode(.v5)],
      linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
    .testTarget(name: "SaurusTests", dependencies: ["Saurus"], path: "Tests"),
  ]
)
