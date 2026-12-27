// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TrashCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TrashCore", targets: ["TrashCore"]),
        .executable(name: "trashpeek", targets: ["trashpeek"]),
    ],
    dependencies: [
        .package(path: "../ArchiveCore")
    ],
    targets: [
        .target(
            name: "TrashCore",
            dependencies: [.product(name: "ArchiveCore", package: "ArchiveCore")]
        ),
        .executableTarget(name: "trashpeek", dependencies: ["TrashCore"]),
        .testTarget(name: "TrashCoreTests", dependencies: ["TrashCore"]),
    ]
)
