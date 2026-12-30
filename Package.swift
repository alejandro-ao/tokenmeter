// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Tokenmeter",
    platforms: [.macOS(.v26)],
    targets: [
        // Homebrew's zstd, linked statically so the built app has no Homebrew dependency.
        .systemLibrary(name: "CZstd"),
        .target(
            name: "TokenCore",
            dependencies: ["CZstd"],
            linkerSettings: [.unsafeFlags(["/opt/homebrew/lib/libzstd.a"])]
        ),
        .executableTarget(name: "Tokenmeter", dependencies: ["TokenCore"]),
        .testTarget(name: "TokenCoreTests", dependencies: ["TokenCore"]),
    ],
    swiftLanguageModes: [.v5]
)
