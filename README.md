<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./docs/assets/nokren-banner-dark.svg">
    <img src="./docs/assets/nokren-banner-light.svg" alt="Nokren" width="100%">
  </picture>
</p>

Nokren is a native macOS app that downloads, converts and transcribes on your Mac. It exists because "HEIC to JPG online" shouldn't mean mailing your photos to a stranger, and nobody remembers ffmpeg flags. One tool, reachable from the window, the menu bar, Finder, the browser and coding agents. No accounts, no telemetry, no server of its own; the network is used only for downloads you start. Free, with nothing to upsell.

- Downloads: video and audio from the sites yt-dlp supports, H.264/AAC MP4 by default, or audio only.
- Images: JPEG, PNG, WebP, AVIF and HEIC, with resizing and removal of location and camera data.
- Audio and video: conversion with ffmpeg (MP3, M4A, FLAC, WAV, Opus; MP4, MKV, WebM, MOV with H.264, HEVC or VP9), hardware-encoded where macOS allows.
- Documents: PDF to Markdown. Fast and Balanced give one `.md`; Agent-Ready gives a folder with an index, sections an agent reads one at a time, page markers and the figures. Scans go through on-device OCR. Locked PDFs work; the password stays in memory.
- Transcription: on-device speech to text with WhisperKit into TXT, SRT, VTT or JSON, with optional speaker labels. Models download only when you ask.
- Links: strips tracking parameters and unwraps redirect links, also straight from the clipboard.
- Presets: chains like "extract audio, then transcribe". Each step writes a new file; a failed step retries from where it stopped.
- Everywhere: a menu bar item to drop files and links on, Finder services (right-click › Services), Share › Nokren, and an extension for Firefox and Chromium browsers.
- For agents: the `nokren` CLI, a local MCP server confined to the folders you name, and an Agent Skill.

Nothing gets overwritten. Results take a free name (`name 2.ext`) next to the original or in the folder you pick, and originals are never touched. Losing your only copy of a file is a feature other tools can keep.

<p align="center">
  <img src="./docs/assets/nokren-transfers.webp" alt="The transfers table with finished image, PDF, transcription and download jobs and one video conversion in progress" width="100%">
</p>
<p align="center">
  <img src="./docs/assets/nokren-inspector.webp" alt="The inspector for a PDF converted to an Agent-Ready package" width="49%">
  <img src="./docs/assets/nokren-transcribe.webp" alt="The transcription sheet with the Small model on this Mac" width="49%">
</p>

## Requirements

- macOS 26 or later. The app is universal, but so far it has run only on Apple silicon with macOS 27.
- Transcription needs Apple silicon: the WhisperKit version Nokren uses crashes on Intel, so on Intel the app, the CLI and the MCP server refuse to transcribe and don't download models.
- ffmpeg for audio and video conversion. Not bundled; the media sheet offers Install with Homebrew when Homebrew is there. Without it, transcription still reads WAV, AIFF, M4A, MP3 and the audio of MP4 and MOV.
- yt-dlp for downloads, installed from Settings › Tools and checked against its published SHA-256.
- 79 MB to 3.1 GB of disk per transcription model.

## Install

1. Download `Nokren-<version>.dmg` from the GitHub release and compare `shasum -a 256 Nokren-<version>.dmg` with `Nokren-<version>.sha256`.
2. Drag Nokren to Applications and open it from there.
3. Nokren is signed ad hoc and not notarized, on purpose. macOS therefore blocks the first launch ("Apple could not verify…"). Open System Settings › Privacy & Security, click Open Anyway next to the message about Nokren, and confirm. It may ask again after an update. Don't remove the quarantine attribute or turn Gatekeeper off: it is annoying here, not wrong.

Share › Nokren: macOS adds share extensions turned off. Turn Nokren on in System Settings › General › Login Items & Extensions › Sharing; Nokren's Settings › General › Share Menu goes there.

Browser extension: not in the stores yet. Load `Extension/` from this repository unpacked (Chrome: `chrome://extensions` › Developer mode › Load unpacked; Firefox: `about:debugging` › This Firefox › Load Temporary Add-on, which lasts until Firefox quits). Nokren registers its helper with every installed browser at launch.

Command line and agents: Settings › Tools › Command Line and Agents copies the commands that link `nokren` onto PATH, register the MCP server with Claude Code or Codex, and link the Agent Skill. Nokren never edits an agent's configuration itself. Homebrew tap, building from source and the release process: [docs/distribution.md](docs/distribution.md).

## Examples

- Drop a folder of HEIC photos on the window, pick WebP and a size: `.webp` files appear next to the originals, in subfolders too.
- Add Link (⌘L), paste a video link, pick Audio Only: the audio lands in Downloads.
- Drop a PDF on the menu bar icon and run Agent-Ready Markdown: a `<name> Markdown/` folder with sections and figures.
- In Finder, right-click recordings › Services › Transcribe with Nokren: transcripts appear next to them. The window stays out of the way.

## CLI

```sh
nokren tools install                                   # fetch yt-dlp, verify SHA-256
nokren download --max-height 1080 --to ~/Movies URL...
nokren download --audio --audio-format mp3 URL
nokren convert --format webp --quality 80 --max-size 2560 photos/*.heic
nokren audio --format mp3 clips/*.mp4
nokren video --format mkv --codec hevc --max-height 1080 movie.mov
nokren transcribe --model small --language ru --format txt,srt --download-model talk.mp4
nokren link clean 'https://youtu.be/dQw4w9WgXcQ?si=abc&t=138'   # → https://youtu.be/dQw4w9WgXcQ?t=138
nokren doc convert --preset agent --to ~/Notes manual.pdf
nokren doc sections manual.pdf && nokren doc read --section s0012 manual.pdf
```

`nokren --help` prints the full syntax. Result paths go to stdout, one per line; progress and errors to stderr. Exit status: 0 success, 1 a job failed, 2 usage error or unavailable model, 3 PDF password needed or wrong, 4 no such PDF section or page, 130/143 interrupted (running ffmpeg and yt-dlp stop, no partial file is left). Per-command options, JSON output and failure handling: [skills/nokren/references](skills/nokren/references).

## Agents

- Agent Skill: `skills/nokren` teaches agents the CLI and the rules for untrusted content. Link it where the agent looks for skills: `ln -s "$PWD/skills/nokren" ~/.claude/skills/nokren` for Claude Code, `<project>/.agents/skills/nokren` for Codex and OpenCode. `skills/nokren-pdf` is the older PDF-only skill; don't install both.
- MCP server: `nokren mcp serve --root DIR` (stdio) exposes the same operations as jobs, confined to the given folders. Tools, protocol and access policy: [docs/mcp.md](docs/mcp.md).

```sh
claude mcp add --scope project nokren -- nokren mcp serve --root "$PWD"   # Claude Code
codex mcp add nokren -- nokren mcp serve --root "$PWD"                    # Codex
```

In a sandboxed agent shell without IOSurface access (Codex `workspace-write`), HEIC/AVIF conversion and transcription fail with an error that says so; run them outside the sandbox.

## Known limitations

- No Developer ID or notarization, deliberately. No automatic updates either: install the next release over the old one.
- No Safari extension; the browser extension isn't in the stores.
- ffmpeg isn't bundled.
- Shortcuts lists Nokren's actions but can't run them: macOS 27.3 refuses App Intents from an app without a Team ID, which an ad hoc signature doesn't have.
- Share › Nokren gets HEIC photos as PNG copies, saved in the download folder, because the Share menu's Format is Automatic. To convert the originals, use Services or drop them on Nokren.
- English and Russian have had a human review. The other 28 languages are machine-checked drafts no native speaker has read.
- Not yet run on an Intel Mac or on macOS 26. It builds for both; whether it runs there is a matter of faith until someone tries.
- VoiceOver and keyboard-only use are designed in but haven't had a full manual pass.

Version 0.1.1, public beta: it works, it has rough edges, and they are listed above. Changes: [CHANGELOG.md](CHANGELOG.md).

## Build

Xcode 27, Swift 6, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
swift test                      # engine tests
swift build                     # the nokren CLI
xcodegen generate               # Nokren.xcodeproj from project.yml
xcodebuild -project Nokren.xcodeproj -scheme Nokren -derivedDataPath build/DerivedData build
scripts/qa/isolated-app.sh build/DerivedData/Build/Products/Debug/Nokren.app   # a copy with its own defaults and home
```

Opt-in suites: `CFFIXED_USER_HOME=$(mktemp -d) NOKREN_TRANSCRIBE=1 swift test --filter TranscriptionTests` downloads the base model into that home; `NOKREN_NETWORK_TESTS=1 swift test --filter NetworkTests` runs yt-dlp against YouTube and real model downloads. Release builds: [docs/distribution.md](docs/distribution.md).

```text
App/                      SwiftUI app: window, menu bar, Finder services, browser bridge
Sources/NokrenCore/       operations, job queue, settings, history; no UI
Sources/nokren/           CLI
Sources/NokrenMCP/        MCP server
Sources/NokrenBridge/     browser protocol, URL policy, socket server, host manifests
Sources/nokren-browser-host/  native messaging relay
Sources/CGPDFShim/        C content-stream scanner for PDF figures
ShareExtension/           Share › Nokren
Extension/                Firefox and Chromium extension
skills/                   Agent Skills
scripts/                  release build and verify, end-to-end checks, localization tools
Vendored/libwebp/         libwebp 1.6.0, built with -O3
```

## Docs

- [Architecture](docs/architecture.md): job flow, file safety, crash recovery, engines, decisions
- [MCP server](docs/mcp.md): protocol, tools, access policy, client setup
- [Browser extension](docs/browser-extension.md): protocol, security boundary, verification
- [Privacy](docs/privacy.md): every network connection and everything stored
- [Distribution](docs/distribution.md): build, verify, release, install
- [Localization](docs/localization.md): workflow, checks, review policy
- [Dependencies](docs/dependencies.md) and [third-party licenses](docs/third-party-licenses.md)

## License

[NO RANSOM LICENSE](LICENSE).
