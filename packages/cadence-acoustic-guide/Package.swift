// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CadenceAcousticGuide",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "CadenceAcousticGuide",
            targets: ["CadenceAcousticGuide"]
        ),
    ],
    targets: [
        .target(
            name: "CadenceAcousticGuide",
            path: "Sources/CadenceAcousticGuide",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "CadenceAcousticGuideTests",
            dependencies: ["CadenceAcousticGuide"],
            path: "Tests/CadenceAcousticGuideTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
