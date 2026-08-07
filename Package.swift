// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Guzzler",
    platforms: [.macOS(.v13)],
    dependencies: [
        // This machine has Xcode Command Line Tools only (no Xcode.app). The
        // CLT toolchain reports Testing as built-in (and warns this package is
        // "deprecated"), but dropping the dependency breaks the build here —
        // `_TestingInternals` isn't actually resolvable without it. Keep this;
        // the deprecation warning is a false positive on a CLT-only install.
        .package(url: "https://github.com/apple/swift-testing.git", from: "0.7.0"),
    ],
    targets: [
        .executableTarget(
            name: "Guzzler"
        ),
        .testTarget(
            name: "GuzzlerTests",
            dependencies: [
                "Guzzler",
                .product(name: "Testing", package: "swift-testing"),
            ]
        ),
    ]
)
