// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacRewind",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacRewind", targets: ["MacRewind"])],
    targets: [
        .target(name: "RewindCore"),
        .target(name: "DiffEngine", dependencies: ["RewindCore"]),
        .target(name: "Collectors", dependencies: ["RewindCore"]),
        .target(name: "AppNetwork", dependencies: ["RewindCore"]),
        .target(name: "ClashControl", dependencies: ["RewindCore"]),
        .target(name: "SnapshotStore", dependencies: ["RewindCore", "DiffEngine"]),
        .target(name: "Permissions"),
        .target(name: "RestoreEngine", dependencies: ["RewindCore", "Collectors", "SnapshotStore", "Permissions"]),
        .executableTarget(name: "MacRewind", dependencies: ["RewindCore", "DiffEngine", "SnapshotStore", "Collectors", "RestoreEngine", "AppNetwork", "ClashControl"]),
        .testTarget(name: "RewindTests", dependencies: ["RewindCore", "DiffEngine", "SnapshotStore", "Collectors", "RestoreEngine", "AppNetwork", "ClashControl"])
    ]
)
