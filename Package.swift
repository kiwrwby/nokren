// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Nokren",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "NokrenCore", targets: ["NokrenCore"]),
        .executable(name: "nokren", targets: ["nokren"]),
        .library(name: "NokrenBridge", targets: ["NokrenBridge"]),
        .executable(name: "nokren-browser-host", targets: ["nokren-browser-host"]),
    ],
    dependencies: [
        // Local path dependency: see Vendored/libwebp/Package.swift for why it is vendored.
        .package(path: "Vendored/libwebp"),
        // Exact: FallbackSamplingDecoder replaces WhisperKit 1.1.1's fallback sampler and mirrors its decoding loop.
        // Update only together with that decoder and its measurements (docs/architecture.md, Transcription).
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift", exact: "1.1.1"),
    ],
    targets: [
        // C shim: re-exports the CGPDF content-stream scanner API that the CoreGraphics Swift
        // module dropped. See Sources/CGPDFShim/include/CGPDFShim.h.
        .target(name: "CGPDFShim"),
        .target(
            name: "NokrenCore",
            dependencies: [
                "CGPDFShim",
                "NokrenBridge",
                .product(name: "libwebp", package: "libwebp"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "SpeakerKit", package: "argmax-oss-swift"),
            ]
        ),
        // Local MCP server (stdio) over NokrenCore, run by `nokren mcp serve`.
        .target(name: "NokrenMCP", dependencies: ["NokrenCore", "NokrenBridge"]),
        .executableTarget(name: "nokren", dependencies: ["NokrenCore", "NokrenMCP"]),
        // Browser extension protocol, socket and manifests. Foundation and Security only, so the
        // native host the browsers start stays small.
        .target(name: "NokrenBridge"),
        .executableTarget(name: "nokren-browser-host", dependencies: ["NokrenBridge"]),
        .testTarget(name: "NokrenCoreTests", dependencies: ["NokrenCore", "NokrenBridge", "NokrenMCP"]),
    ]
)
