// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BatonLock",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "BatonZipCore", targets: ["BatonZipCore"]),
        .library(name: "BatonCardCore", targets: ["BatonCardCore"]),
        .executable(name: "BatonLock", targets: ["BatonLockApp"]),
    ],
    targets: [
        .target(
            name: "BatonZipCore",
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        ),
        .target(
            name: "BatonCardCore"
        ),
        .executableTarget(
            name: "BatonLockApp",
            dependencies: ["BatonZipCore", "BatonCardCore"],
            exclude: []
        ),
        .testTarget(
            name: "BatonZipCoreTests",
            dependencies: ["BatonZipCore"]
        ),
        .testTarget(
            name: "BatonCardCoreTests",
            dependencies: ["BatonCardCore", "BatonZipCore"],
            resources: [
                .copy("Fixtures/baton-card-vectors.json"),
            ]
        ),
    ]
)
