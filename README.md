<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/nokren-banner-dark.svg">
    <img src="./docs/assets/nokren-banner-light.svg" alt="Nokren" width="100%">
  </picture>
</p>

Nokren is a free Mac app for downloading media, converting files and transcribing speech. It turns PDFs into Markdown and strips tracking parameters from links. File processing stays on your Mac. No account or telemetry.

[Download the public beta](https://github.com/kiwrwby/nokren/releases) · [Changelog](CHANGELOG.md) · [Privacy](docs/privacy.md)

<p align="center">
  <img src="./docs/assets/nokren-transfers.webp" alt="The transfers table with finished image, PDF, transcription and download jobs and one video conversion in progress" width="100%">
</p>
<p align="center">
  <img src="./docs/assets/nokren-inspector.webp" alt="The inspector for a PDF converted to an Agent-Ready package" width="49%">
  <img src="./docs/assets/nokren-transcribe.webp" alt="The transcription sheet with the Small model on this Mac" width="49%">
</p>

## Install

Requires **macOS 26 or later**. The app is universal. Transcription and speech model downloads require **Apple silicon**.

1. Get the `.dmg` and `.sha256` files from the [same release](https://github.com/kiwrwby/nokren/releases). Compare the output of `shasum -a 256 Nokren-*.dmg` with the DMG entry in the checksum file.
2. Open the disk image, drag Nokren to Applications and launch it from there.
3. The app is signed ad hoc and isn't notarized. If macOS can't verify Nokren and you trust the download, go to **System Settings → Privacy & Security → Open Anyway** and confirm. Leave Gatekeeper on.

To update, replace the app in Applications. Your settings, history and models stay put.

| Task | What you need |
|---|---|
| Video and audio downloads | **Settings → Tools → yt-dlp**. Nokren checks the download against the published SHA-256. |
| Media conversion and merging separate streams | **ffmpeg**. Run `brew install ffmpeg` or use **Install with Homebrew** in the media sheet. |
| Transcription | Choose a model in **Settings → Transcription** (79 MB to 3.1 GB). **Always Ask** is the default. Choose **Automatic** to fetch missing models or **Offline Only** to block downloads. |

Transcription works without ffmpeg for WAV, AIFF, M4A, MP3, MP4 and MOV. To enable **Share → Nokren**, open **Settings → General → Share Menu**.

## Examples

- **Photos.** Drop a folder of HEICs on the window, pick WebP and set a maximum size. You can strip location and camera data in the same step.
- **Video.** Press ⌘L and paste a link. Downloads prefer H.264/AAC in MP4. Choose **Audio Only** for the soundtrack or **Whole Playlist** for the entire list.
- **Recordings.** In Finder, right-click a file and choose **Services → Transcribe with Nokren**. Export TXT, SRT, VTT or JSON, with optional speaker labels.
- **PDFs.** Drop a PDF on the menu bar icon. Fast and Balanced produce one Markdown file. Agent-Ready writes a folder with an index, sections and any extracted figures. Scans go through local OCR. [What gets cached](docs/privacy.md#stored-on-this-mac).
- **Links.** Strip tracking parameters from the clipboard or use the [Firefox and Chromium extension](docs/browser-extension.md#install).

Right-click a result to use it in another job. Save common steps as a preset, like extracting audio and then transcribing it. Retry picks up at the failed step.

Nokren keeps the original. If `talk.txt` already exists, a new transcript and its subtitles become `talk 2.txt` and `talk 2.srt`.

## CLI

Under **Settings → Tools → Command Line and Agents**, copy the command to put `nokren` on your PATH.

```sh
nokren tools install                         # install yt-dlp
nokren download --max-height 1080 --to ~/Movies "$URL"
nokren convert --format webp --quality 80 --max-size 2560 photos/*.heic
nokren audio --format mp3 clips/*.mp4
nokren video --format mkv --codec hevc --max-height 1080 movie.mov
nokren transcribe --model small --language ru --format txt,srt --download-model talk.mp4
nokren link clean 'https://youtu.be/dQw4w9WgXcQ?si=abc&t=138'
nokren doc convert --preset agent --to ~/Notes manual.pdf
nokren doc read --pages 2-4 manual.pdf
```

Set `URL` to a video link for the download example. File jobs print output paths to stdout and progress and errors to stderr. See `nokren --help`, the [command reference](skills/nokren/references) and [exit codes](skills/nokren/references/errors.md).

## Agents

[Register the local MCP server](docs/mcp.md#clients) with Claude Code, Codex or OpenCode. Choose which folders to share with `--root`. To use the CLI directly, [link the bundled skill](docs/distribution.md#installing).

## Known limitations

- **Share** can send a PNG copy of an HEIC photo when Format is set to Automatic. Use Finder Services or drag the original to Nokren to keep the HEIC input.
- **Shortcuts** lists the actions but macOS 27.3 refuses to run them without a Team ID.
- **Safari** has no extension. Install the Firefox or Chromium version manually.
- **Intel** builds have only been checked under Rosetta. The app has been tested on Apple silicon with macOS 27. Testing on macOS 26, a full VoiceOver pass and keyboard-only testing are still pending.
- English and Russian have been reviewed. The other 28 translations are drafts.

## Build

Use Xcode 27, Swift 6 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
swift test
swift build
xcodegen generate
xcodebuild -project Nokren.xcodeproj -scheme Nokren -derivedDataPath build/DerivedData build
scripts/qa/isolated-app.sh build/DerivedData/Build/Products/Debug/Nokren.app
```

The last command launches a separate copy with its own settings and home directory. See [distribution](docs/distribution.md) for opt-in tests and release builds.

## Docs

[Architecture](docs/architecture.md) · [Browser extension](docs/browser-extension.md) · [MCP](docs/mcp.md) · [Privacy](docs/privacy.md) · [Localization](docs/localization.md) · [Dependencies](docs/dependencies.md) · [Third-party licenses](docs/third-party-licenses.md)

## License

[NO RANSOM LICENSE](LICENSE).
