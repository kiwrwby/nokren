# Third-party code and licenses

**english** / [русский](third-party-licenses.ru.md) · [nokren](../README.md)

Inventory of what a release build contains and what it only uses at runtime. Checked 2026-11-30 against a release build from a clean clone (`scripts/release/build.sh`, commit a786bff, arm64 + x86_64): `strings` and `otool -L` on each binary, `Package.resolved`, and the vendored sources. Nokren's own code is under the NO RANSOM LICENSE (`LICENSE`, bundled as `Contents/Resources/LICENSE.txt`); its clause 5 leaves the components below under their own licenses.

## Compiled into the bundle

| Component | Version | Source | License | In which binary | How it's built |
|---|---|---|---|---|---|
| libwebp (with sharpyuv) | 1.6.0 (upstream tag v1.6.0, via SDWebImage/libwebp-Xcode 1.6.0) | `Vendored/libwebp`, `libwebp/src` and `libwebp/sharpyuv` only | BSD-3-Clause, plus Google's patent grant (`PATENTS`) | `Contents/MacOS/Nokren`, `Contents/Helpers/nokren` | SwiftPM path package, static, C at `-O3` in every configuration, both architectures; no changes to the sources |
| WhisperKit, SpeakerKit | argmax-oss-swift 1.1.1 (revision 1bbc57cb7fe6410248a685b1c5a3c6d56adc2ed4) | github.com/argmaxinc/argmax-oss-swift | MIT | `Nokren`, `nokren` | SwiftPM, static; products `WhisperKit` and `SpeakerKit` (TTSKit and ArgmaxCLI aren't linked) |
| ArgmaxCore (Hub and Tokenizers derived from huggingface/swift-transformers 1.1.6, modified by Argmax) | same package | `Sources/ArgmaxCore/External` | MIT for Argmax's code; Apache-2.0 for the derived files (package `NOTICES`) | `Nokren`, `nokren` | linked as WhisperKit's dependency |

`Contents/Helpers/nokren-browser-host` contains only Nokren's own code and Apple's frameworks. No third-party dynamic library or framework is in the bundle (`otool -L` lists only `/System` and `/usr/lib`).

`swift-argument-parser` 1.8.2 is in `Package.resolved` only because argmax-oss-swift's CLI target uses it; it isn't linked.

### Obligations and how the build meets them

- BSD-3-Clause (libwebp): the copyright notice, conditions and disclaimer must accompany the binary; the names may not be used to endorse. `App/Resources/ThirdPartyNotices.txt` (in the bundle at `Contents/Resources/ThirdPartyNotices.txt`) carries `COPYING` and `PATENTS` verbatim.
- MIT (argmax-oss-swift): the copyright and permission notice must be included; the notices file carries the package `LICENSE`.
- Apache-2.0 (swift-transformers parts): a copy of the license, the original copyright notices and a statement that files were changed. The package `NOTICES` (which says Argmax modified them and includes the license text) is in the notices file. Whether upstream swift-transformers ships a `NOTICE` file of its own that must also be reproduced: not checked; the vendored copy carries none.
- `scripts/release/notices.sh` regenerates the notices file from the vendored and checked-out sources, and `build.sh` refuses a stale one; `verify.sh` checks it is in the bundle.

## Used at runtime, not redistributed

| Component | How Nokren gets it | License | Note |
|---|---|---|---|
| yt-dlp (`yt-dlp_macos`) | Downloaded on request from github.com/yt-dlp/yt-dlp releases into Application Support after a SHA-256 check | Unlicense | Its PyInstaller bundle carries Python and other components under their own licenses; Nokren doesn't ship it |
| ffmpeg / ffprobe | Found on the system (Homebrew); Install with Homebrew runs `brew install ffmpeg` on the user's click | LGPL-2.1+ or GPL depending on the build (Homebrew's is GPL with x264/x265) | Nokren runs it as a separate process and doesn't ship it. Bundling it later needs an LGPL-only build (no `--enable-gpl`, no x264/x265), its source offer and notices |
| Deno, Node or Bun | Found on the system | MIT | yt-dlp's JavaScript runtime for YouTube |
| Whisper Core ML models (`argmaxinc/whisperkit-coreml`) | Downloaded on request into the model folder | MIT (repository); OpenAI's Whisper weights Apache-2.0 | Custom models from other repositories carry their own terms, shown by their repository, not by Nokren |
| Whisper tokenizers (`openai/whisper-*`) | Downloaded with the model | Apache-2.0 | |
| SpeakerKit pyannote models (`argmaxinc/speakerkit-coreml`, commit 556fc52) | Downloaded on request (speaker identification) into `speakerkit-pyannote-v3` in the model folder | Repository CC BY 4.0. Core ML conversions by Argmax of pyannote/segmentation-3.0 (MIT), the WeSpeaker ResNet34 VoxCeleb embedding as packaged by pyannote (CC BY 4.0) and the VBx PLDA (Apache-2.0) | CC BY 4.0 asks for attribution, a license link and a note of changes when redistributed. Nokren doesn't redistribute the files; the attribution is in Settings › Transcription and in `ThirdPartyNotices.txt` all the same |

Apple frameworks (SwiftUI, AppKit, PDFKit, Vision, Core ML, AVFoundation, CryptoKit, App Intents) and SF Symbols are used under the Xcode and SDK license.

## Browser extension

`Extension/` is Nokren's own code with no third-party libraries. It isn't in the app bundle; store listings would ship it separately.
