// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "CadencePilotKit",
  defaultLocalization: "en",
  platforms: [
    .iOS(.v18),
    // macOS only so `swift test` runs the model, audio and export tests on a Mac.
    .macOS(.v15),
  ],
  products: [
    .library(name: "CadencePilotKit", targets: ["CadencePilotKit"])
  ],
  targets: [
    .target(
      name: "CadencePilotKit",
      path: "Sources/CadencePilotKit",
      resources: [.process("Resources")],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .testTarget(
      name: "CadencePilotKitTests",
      dependencies: ["CadencePilotKit"],
      path: "Tests/CadencePilotKitTests",
      resources: [.copy("Fixtures")],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
  ]
)
