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
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode", exact: "1.6.0"),
    ],
    targets: [
        .target(
            name: "NokrenCore",
            dependencies: [.product(name: "libwebp", package: "libwebp-Xcode")]
        ),
        .executableTarget(name: "nokren", dependencies: ["NokrenCore"]),
        .testTarget(name: "NokrenCoreTests", dependencies: ["NokrenCore"]),
    ]
)
