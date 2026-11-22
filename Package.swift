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
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift", from: "1.1.1"),
    ],
    targets: [
        // C shim: re-exports the CGPDF content-stream scanner API that the CoreGraphics Swift
        // module dropped. See Sources/CGPDFShim/include/CGPDFShim.h.
        .target(name: "CGPDFShim"),
        .target(
            name: "NokrenCore",
            dependencies: [
                "CGPDFShim",
                .product(name: "libwebp", package: "libwebp"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
            ]
        ),
        .executableTarget(name: "nokren", dependencies: ["NokrenCore"]),
        .testTarget(name: "NokrenCoreTests", dependencies: ["NokrenCore"]),
    ]
)
