// swift-tools-version:5.10
import PackageDescription

// kyber. builds with Swift Package Manager so it works with Command Line Tools alone.
// scripts/build-app.sh turns the `Kyber` executable into build/kyber.app.
let package = Package(
    name: "kyber",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "Kyber", targets: ["Kyber"]),
        .executable(name: "kyber-selftest", targets: ["kyber-selftest"]),
        .executable(name: "sfctl", targets: ["sfctl"]),
    ],
    targets: [
        // Vendored SyncForge engine (MIT). See Vendor/SyncForgeKit/UPSTREAM.md for the pinned commit and local changes.
        .target(
            name: "SyncForgeRT",
            path: "Vendor/SyncForgeKit/Sources/SyncForgeRT",
            cSettings: [.define("NDEBUG", .when(configuration: .release))],
            linkerSettings: [.linkedFramework("CoreAudio")]
        ),
        .target(
            name: "SyncForgeCore",
            dependencies: ["SyncForgeRT"],
            path: "Vendor/SyncForgeKit/Sources/SyncForgeCore",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
            ]
        ),
        // Upstream's headless hardware tool, kept for the Phase 1 baseline test.
        .executableTarget(name: "sfctl", dependencies: ["SyncForgeCore"], path: "Vendor/SyncForgeKit/Sources/sfctl"),

        // kyber. app logic: settings, state machine, engine adapter. No SwiftUI, so it is testable headless.
        .target(name: "KyberCore", dependencies: ["SyncForgeCore"], path: "Sources/KyberCore"),
        // The menu-bar app.
        .executableTarget(name: "Kyber", dependencies: ["KyberCore"], path: "Sources/Kyber"),
        // Assertion-based tests that run without XCTest (Command Line Tools ship no XCTest).
        .executableTarget(name: "kyber-selftest", dependencies: ["KyberCore", "SyncForgeCore"], path: "Sources/kyber-selftest"),
    ]
)
