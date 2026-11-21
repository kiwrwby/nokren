// swift-tools-version:5.9
// Vendored from SDWebImage/libwebp-Xcode 1.6.0 (upstream libwebp tag v1.6.0), trimmed to the
// sources the SPM target actually compiles (src + sharpyuv + headers). Local copy exists for one
// reason: the encoder must be built optimized even in Debug configurations. With SwiftPM's default
// Debug C flags (-O0) a 36 MP HEIC → WebP encode takes ~37 s; at -O3 the same encode is ~1.9 s,
// matching cwebp. unsafeFlags are permitted because this package is referenced by path only.
import PackageDescription

let package = Package(
    name: "libwebp",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "libwebp", targets: ["libwebp"]),
    ],
    targets: [
        .target(
            name: "libwebp",
            dependencies: [],
            path: ".",
            exclude: ["Package.swift", "COPYING", "PATENTS"],
            sources: ["libwebp/src", "libwebp/sharpyuv"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("libwebp"),
                .unsafeFlags(["-O3"]),
            ]
        )
    ]
)
