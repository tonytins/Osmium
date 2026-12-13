// swift-tools-version: 6.4

// Host tools for working on Osmium. The kernel itself is built by the
// Makefile, since SwiftPM can't build for a bare-metal target.

import PackageDescription

let package = Package(
    name: "Osmium",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "osmium-test", targets: ["TestRunner"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.0"),
    ],
    targets: [
        // Reads a test kernel's serial output and decides whether the suite
        // passed. Plain Swift with no process handling, so tests feed it text.
        .target(name: "TestProtocol"),
        // osmium-test: boots a test kernel in QEMU and reports on it.
        .executableTarget(
            name: "TestRunner",
            dependencies: [
                "TestProtocol",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
        ),
        .testTarget(
            name: "TestProtocolTests",
            dependencies: ["TestProtocol"],
        ),
        // Runs QEMURun against shell scripts standing in for QEMU, to check
        // when input is sent.
        .testTarget(
            name: "TestRunnerTests",
            dependencies: ["TestRunner"],
        ),
        // Runs tools/version.sh, which the Makefile uses, against
        // throwaway Git repositories.
        .testTarget(name: "VersionScriptTests"),
    ],
)
