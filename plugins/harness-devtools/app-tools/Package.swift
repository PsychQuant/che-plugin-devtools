// swift-tools-version: 6.0
import PackageDescription

// Commands shared by the app-* skills. No dependencies: it runs from source on the user's Mac.
let package = Package(
    name: "app-tools",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AppTools"),
        .executableTarget(name: "app-tools", dependencies: ["AppTools"]),
        .testTarget(name: "AppToolsTests", dependencies: ["AppTools"])
    ]
)
