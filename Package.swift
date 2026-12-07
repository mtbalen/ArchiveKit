// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "ArchiveKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ArchiveKit", targets: ["ArchiveKit"])],
    targets: [
        .target(name: "CArchiveKit", linkerSettings: [.linkedLibrary("archive")]),
        .target(name: "ArchiveKit", dependencies: ["CArchiveKit"]),
        .testTarget(name: "ArchiveKitTests", dependencies: ["ArchiveKit"], resources: [.copy("Fixtures")]),
    ]
)
