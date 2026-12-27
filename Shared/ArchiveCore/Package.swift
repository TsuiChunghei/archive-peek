// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ArchiveCore",
    // SWCompression 4.9 requires macOS 14; Quick Look app extensions need 13+, so 14 is
    // the floor either way.
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ArchiveCore", targets: ["ArchiveCore"]),
        .executable(name: "apeek", targets: ["apeek"]),
    ],
    dependencies: [
        .package(url: "https://github.com/tsolomko/SWCompression", from: "4.0.0")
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
