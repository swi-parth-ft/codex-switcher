// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CodexSwitcherMenuBar",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(
            name: "CodexSwitcherMenuBar",
            targets: ["CodexSwitcherMenuBar"]
        ),
    ],
    targets: [
        .executableTarget(
            name: "CodexSwitcherMenuBar",
            path: "Sources/CodexSwitcherMenuBar"
        ),
        .testTarget(
            name: "CodexSwitcherMenuBarTests",
            dependencies: ["CodexSwitcherMenuBar"],
            path: "Tests/CodexSwitcherMenuBarTests"
        ),
    ]
)
