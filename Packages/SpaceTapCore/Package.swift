// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpaceTapCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "SpaceTapCore", targets: ["SpaceTapCore"])],
    targets: [
        .target(name: "SpaceTapCore"),
        .testTarget(name: "SpaceTapCoreTests", dependencies: ["SpaceTapCore"]),
    ]
)
