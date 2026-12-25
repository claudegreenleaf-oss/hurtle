// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "HurtleCore"),
    .testTarget(name: "HurtleCoreTests", dependencies: ["HurtleCore"]),
]
// The app needs Metal and AppKit; the core and its tests also build on Linux.
#if os(macOS)
targets.append(.executableTarget(name: "Hurtle", dependencies: ["HurtleCore"]))
#endif

let package = Package(name: "Hurtle", platforms: [.macOS(.v13)], targets: targets)
