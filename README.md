# Nokren

Local-first macOS multitool: download video and audio with yt-dlp, convert and compress images, convert media with ffmpeg, transcribe speech on-device with WhisperKit. No accounts, no telemetry, nothing leaves the Mac except the downloads you ask for.

Requires macOS 26+. Development: Xcode 27, Swift 6, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## Build

```sh
swift test                      # engine tests
NOKREN_TRANSCRIBE=1 swift test  # + transcription tests (network: downloads the base model once)
NOKREN_NETWORK_TESTS=1 swift test --filter NetworkTests  # network: yt-dlp against YouTube, cancelled model download
swift build                     # builds the nokren CLI
xcodegen generate               # creates Nokren.xcodeproj from project.yml
xcodebuild -project Nokren.xcodeproj -scheme Nokren -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Nokren.app
```

## CLI

```sh
nokren tools install            # fetch yt-dlp, verify SHA-256
nokren download --max-height 1080 --compatible --to ~/Movies URL...
nokren download --audio --audio-format mp3 URL
nokren convert --format webp --quality 80 --max-size 2560 photos/*.heic
nokren audio --format mp3 --quality 192 clips/*.mp4
nokren video --format mkv --codec hevc --max-height 1080 movie.mov
nokren transcribe --model small --language ru --format txt,srt --download-model talk.mp4
nokren link clean 'https://youtu.be/dQw4w9WgXcQ?si=abc&t=42'   # → https://youtu.be/dQw4w9WgXcQ?t=42
pbpaste | nokren link clean --json --copy
```

Result paths go to stdout, one per line; progress and errors go to stderr. Exit status 1 if any job failed.

`nokren link clean` prints one line per input (the cleaned link, or the input unchanged), or one JSON object per line with `--json` (`original`, `cleaned`, `status`: cleaned/clean/skipped/invalid, `removed`, `unwrapped`, `warnings`). It makes no network requests. Exit 0 when every input was a web link, 1 when one wasn't, 2 on a usage error.

## Docs

- [Architecture](docs/architecture.md): operation flow, file-safety rules, download staging
- [Research](docs/research.md): reference projects and the decisions they led to
- [Dependencies](docs/dependencies.md): licenses
- [Backlog](docs/backlog.md)
