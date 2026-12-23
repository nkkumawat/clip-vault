// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClipVault",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ClipVault", targets: ["ClipVault"]),
        .library(name: "ClipVaultCore", targets: ["ClipVaultCore"]),
    ],
    targets: [
        // All non-UI logic: capture, storage, search, security, automation, tools.
        .target(
            name: "ClipVaultCore",
            path: "Sources/ClipVaultCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // The menu bar application (AppKit + SwiftUI).
        .executableTarget(
            name: "ClipVault",
            dependencies: ["ClipVaultCore"],
            path: "Sources/ClipVault"
        ),
        .testTarget(
            name: "ClipVaultCoreTests",
            dependencies: ["ClipVaultCore"],
            path: "Tests/ClipVaultCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
