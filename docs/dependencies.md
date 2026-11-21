# Dependencies and licenses

| Dependency | How it's used | License | Shipped in the app |
|---|---|---|---|
| [libwebp-Xcode](https://github.com/SDWebImage/libwebp-Xcode) 1.6.0 (libwebp 1.6.0) | WebP encoding and mux, linked statically via SwiftPM | BSD-3-Clause | yes |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) `yt-dlp_macos` | Separate process; downloaded at runtime into Application Support after a SHA-256 check | Unlicense | no |
| ffmpeg | Separate process, used by yt-dlp for merging and audio extraction; currently found on the system (Homebrew) | LGPL/GPL depending on build | no |
| deno / node / bun | Separate process, JS runtime for yt-dlp's YouTube extractor; found on the system | MIT | no |

Before bundling ffmpeg: use an LGPL-only build (no `--enable-gpl`, no x264/x265) and ship its source offer.

Rejected: pngquant, gifsicle, jpegoptim (GPL), cwebp subprocess (libwebp in-process does the same with metadata).
