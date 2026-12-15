// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "WalkPadControl",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WalkPadControlCore", targets: ["WalkPadControlCore"]),
        .executable(name: "WalkPadControlApp", targets: ["WalkPadControlApp"]),
    ],
    targets: [
        // Headless, camera-free core: config, vision models, classifier, state machine, actions.
        .target(
            name: "WalkPadControlCore",
            path: "Sources/WalkPadControlCore"
        ),
        // Menu bar app (SwiftUI + AppKit). Packaged into WalkPadControl.app by scripts/build-app.sh.
        .executableTarget(
            name: "WalkPadControlApp",
            dependencies: ["WalkPadControlCore"],
            path: "Sources/WalkPadControlApp"
        ),
        .testTarget(
            name: "WalkPadControlTests",
            dependencies: ["WalkPadControlCore"],
            path: "Tests/WalkPadControlTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
