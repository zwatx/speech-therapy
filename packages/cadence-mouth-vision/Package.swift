// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "CadenceMouthVision",
  platforms: [
    .iOS(.v18),
    .macOS(.v15),
  ],
  products: [
    .library(name: "CadenceMouthVision", targets: ["CadenceMouthVision"]),
    // Development tool (macOS): crop extraction, demo rendering, latency.
    .executable(name: "mouth-vision-tool", targets: ["MouthVisionTool"]),
  ],
  targets: [
    .target(
      name: "CadenceMouthVision",
      path: "Sources/CadenceMouthVision",
      resources: [.copy("Resources/MouthStateNet.mlmodelc"), .copy("Resources/MouthStateNet.json"), .copy("Resources/ATTRIBUTION.txt")],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
      name: "MouthVisionTool",
      dependencies: ["CadenceMouthVision"],
      path: "Sources/MouthVisionTool",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .testTarget(
      name: "CadenceMouthVisionTests",
      dependencies: ["CadenceMouthVision"],
      path: "Tests/CadenceMouthVisionTests",
      resources: [.copy("Fixtures")],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
  ]
)
