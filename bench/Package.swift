// swift-tools-version: 6.3
import PackageDescription

// Standalone measurement tool. This harness stays out of the app and
// measures the same CStrafe gesture synthesis the app uses.
let package = Package(
    name: "bench",
    platforms: [
        .macOS(.v15)
    ],
    dependencies: [
        // Give the local package a stable name even when the checkout is renamed.
        .package(name: "strafe", path: "..")
    ],
    targets: [
        .executableTarget(
            name: "bench",
            dependencies: [
                .product(name: "CStrafe", package: "strafe")
            ],
            path: "Sources/bench",
            swiftSettings: [
                // Match the main repo: Swift 6 strict concurrency, warnings are
                // errors. No third-party deps anywhere.
                .unsafeFlags(["-warnings-as-errors"])
            ]
        )
    ]
)
