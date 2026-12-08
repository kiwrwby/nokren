# Dependencies and licenses

| Dependency | How it's used | License | Shipped in the app |
|---|---|---|---|
| [libwebp](https://github.com/webmproject/libwebp) 1.6.0 | WebP encoding and mux, linked statically via SwiftPM | BSD-3-Clause (+ patent grant) | yes |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) `yt-dlp_macos` | Separate process; downloaded at runtime into Application Support after a SHA-256 check | Unlicense | no |
| ffmpeg | Separate process, used by yt-dlp and by media conversion (audio extraction, video conversion; ffprobe for probing); found on the system (Homebrew) | LGPL/GPL depending on build | no |
| [argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift) 1.1.1, pinned exactly (WhisperKit, SpeakerKit, ArgmaxCore) | On-device speech-to-text, linked via SwiftPM; ArgmaxCore carries modified Hub/Tokenizers code from huggingface/swift-transformers 1.1.6 | MIT; vendored swift-transformers parts Apache-2.0 (see the package's `NOTICES`) | yes |
| Whisper Core ML models from [argmaxinc/whisperkit-coreml](https://huggingface.co/argmaxinc/whisperkit-coreml) | Downloaded at runtime on explicit request into Application Support | MIT (repo); original weights `openai/whisper-*` Apache-2.0 | no |
| Whisper tokenizers from `openai/whisper-base`, `-small`, `-large-v3` | `tokenizer.json` + `tokenizer_config.json`, downloaded with the model | Apache-2.0 | no |
| deno / node / bun | Separate process, JS runtime for yt-dlp's YouTube extractor; found on the system | MIT | no |

libwebp is vendored under `Vendored/libwebp` (from SDWebImage/libwebp-Xcode 1.6.0, trimmed to `src`, `sharpyuv` and headers) because the encoder must be compiled with `-O3` in every configuration: SwiftPM builds remote dependencies with the consumer's flags, and a Debug (-O0) build encodes a 36 MP photo ~20× slower (~37 s vs ~1.9 s, matching cwebp). The local package also carries `COPYING` and `PATENTS` from upstream. `unsafeFlags(["-O3"])` is allowed because the package is referenced by path only.

`swift-argument-parser` appears in `Package.resolved` only because argmax-oss-swift's own CLI target uses it; it isn't linked into Nokren.

PDF to Markdown uses only system frameworks (PDFKit, Vision, CryptoKit); no third-party code or models are added. The token measurements in tests reuse the Whisper tokenizer that's already in the model store.

The app bundle carries `Contents/Resources/ThirdPartyNotices.txt` with libwebp's and argmax-oss-swift's license texts (`scripts/release/notices.sh` regenerates `App/Resources/ThirdPartyNotices.txt`; the release build refuses a stale one). yt-dlp, ffmpeg, models and tokenizers are fetched or found at runtime, not redistributed.

Before bundling ffmpeg: use an LGPL-only build (no `--enable-gpl`, no x264/x265) and ship its source offer.

Rejected: pngquant, gifsicle, jpegoptim (GPL), cwebp subprocess (libwebp in-process does the same with metadata).
