// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ArchiveCore",
    // SWCompression 4.9 raised its own floor to macOS 14. 4.8.7 is the newest release
    // that still builds for macOS 10.13, so the range stops just below 4.9 — the
    // archive formats are read the same way there, and the app keeps its floor.
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "ArchiveCore", targets: ["ArchiveCore"]),
        .executable(name: "apeek", targets: ["apeek"]),
    ],
    dependencies: [
        .package(url: "https://github.com/tsolomko/SWCompression", "4.0.0"..<"4.9.0")
    ],
    targets: [
        .target(
            name: "ArchiveCore",
            dependencies: [.product(name: "SWCompression", package: "SWCompression")]
        ),
        .executableTarget(name: "apeek", dependencies: ["ArchiveCore"]),
        .testTarget(name: "ArchiveCoreTests", dependencies: ["ArchiveCore"]),
    ]
)
