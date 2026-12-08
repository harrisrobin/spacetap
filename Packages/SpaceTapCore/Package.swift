// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpaceTapCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "SpaceTapCore", targets: ["SpaceTapCore"]),
        // What the `spacetap` command and the Mac companion share: the local
        // socket's messages, a permission hook's request and answer, and the
        // agent settings file. The iPad never links it.
        .library(name: "SpaceTapCommand", targets: ["SpaceTapCommand"]),
    ],
    targets: [
        .target(name: "SpaceTapCore"),
        .target(name: "SpaceTapCommand"),
        .testTarget(name: "SpaceTapCoreTests", dependencies: ["SpaceTapCore"]),
        .testTarget(name: "SpaceTapCommandTests", dependencies: ["SpaceTapCommand"]),
    ]
)
