// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Nokren",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "NokrenCore", targets: ["NokrenCore"]),
        .executable(name: "nokren", targets: ["nokren"]),
    ],
    dependencies: [
        // Local path dependency: see Vendored/libwebp/Package.swift for why it is vendored.
        .package(path: "Vendored/libwebp"),
    ],
    targets: [
        .target(
            name: "NokrenCore",
            dependencies: [.product(name: "libwebp", package: "libwebp")]
        ),
        .executableTarget(name: "nokren", dependencies: ["NokrenCore"]),
        .testTarget(name: "NokrenCoreTests", dependencies: ["NokrenCore"]),
    ]
)
