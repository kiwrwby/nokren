<div align="center">
  <img src="./docs/assets/nokren-header.svg" alt="Nokren, a local macOS multitool" width="100%" />
</div>

<br>

```text
+══════════════════════════════════════════════════════════════════════+
║                                NOKREN                                ║
+══════════════════════════════════════════════════════════════════════+
║                                                                      ║
║   local macOS multitool · macOS 26+                                  ║
║                                                                      ║
║ ├──│» downloads                                                      ║
║ │     └──│» yt-dlp · video or audio · H.264/AAC MP4 by default       ║
║ │                                                                    ║
║ ├──│» conversion                                                     ║
║ │     ├──│» images: ImageIO + libwebp                                ║
║ │     └──│» audio / video: ffmpeg, VideoToolbox for H.264/HEVC       ║
║ │                                                                    ║
║ ├──│» transcription                                                  ║
║ │     └──│» WhisperKit on-device · txt / srt / vtt / json            ║
║ │                                                                    ║
║ ├──│» PDF to Markdown                                                ║
║ │     └──│» PDFKit + Vision · sections · page markers · figures      ║
║ │                                                                    ║
║ ├──│» links                                                          ║
║ │     └──│» tracking parameters out · redirect wrappers unwrapped    ║
║ │                                                                    ║
║ ├──│» surfaces                                                       ║
║ │     ├──│» app · menu bar · Finder Quick Actions · browser          ║
║ │     └──│» nokren CLI · MCP server · Agent Skill                    ║
║ │                                                                    ║
║ └──│» no accounts · no telemetry · originals never modified          ║
║                                                                      ║
+══════════════════════════════════════════════════════════════════════+
```

<div align="center">
  <code>network: on request&nbsp; / &nbsp;accounts: none&nbsp; / &nbsp;telemetry: none&nbsp; / &nbsp;originals: untouched</code>
</div>

## what it is

Local-first macOS multitool: download video and audio with yt-dlp, convert and compress images, convert media with ffmpeg, transcribe speech on-device with WhisperKit, turn PDFs into Markdown agents can read in parts, and clean tracking parameters out of links. No accounts, no telemetry, nothing leaves the Mac except the downloads you ask for.

Requires macOS 26+. Development: Xcode 27, Swift 6, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## works now

```text
downloads (yt-dlp)                    [██████████] implemented
image conversion (ImageIO, libwebp)   [██████████] implemented
audio / video conversion (ffmpeg)     [██████████] implemented
on-device transcription (WhisperKit)  [██████████] implemented
PDF to Markdown + figures             [██████████] implemented
link cleaning + clipboard             [██████████] implemented
nokren CLI                            [██████████] implemented
MCP server (stdio)                    [██████████] implemented
Agent Skill                           [██████████] implemented
browser extension: Firefox, Chromium  [██████████] implemented
browser extension: Safari             [░░░░░░░░░░] not started
Developer ID + notarization           [░░░░░░░░░░] blocked: no signing identity
bundled ffmpeg, updates               [░░░░░░░░░░] not started
```

## one job flow

```text
window · menu bar · Finder        browser extension         nokren mcp serve
          │                               │                         │
          │                     nokren-browser-host                 │
          │                               │                         │
          ▼                               ▼                         ▼
   AppModel.queue  <──────────────  app socket              JobQueue (own)
          │                                                         │
          └───────────────────────────┬─────────────────────────────┘
                                      ▼
                     JobSpec ──> JobEngine <── nokren CLI
                                      │
       yt-dlp · ImageIO + libwebp · ffmpeg · WhisperKit · PDFKit + Vision
```

Every surface describes an operation as a `JobSpec`. The app, the browser extension and the MCP server queue it on a `JobQueue` (separate network and local lanes); the CLI runs it on `JobEngine` directly. Results go to a hidden temp file and are published with an exclusive rename, so an existing file is never replaced (`name 2.ext`). Details: [architecture.md](docs/architecture.md).

## build

```sh
swift test                      # engine tests
NOKREN_TRANSCRIBE=1 swift test  # + transcription tests (network: downloads the base model once)
NOKREN_NETWORK_TESTS=1 swift test --filter NetworkTests  # network: yt-dlp against YouTube, model downloads into a temporary store
swift build                     # builds the nokren CLI
xcodegen generate               # creates Nokren.xcodeproj from project.yml
xcodebuild -project Nokren.xcodeproj -scheme Nokren -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Nokren.app
scripts/release/build.sh        # universal release app with the CLI and skill inside (docs/distribution.md)
```

## cli

```sh
nokren tools install            # fetch yt-dlp, verify SHA-256
nokren download --max-height 1080 --to ~/Movies URL...   # H.264/AAC MP4; --no-compatible for VP9/AV1
nokren download --audio --audio-format mp3 URL
nokren convert --format webp --quality 80 --max-size 2560 photos/*.heic
nokren audio --format mp3 --quality 192 clips/*.mp4
nokren video --format mkv --codec hevc --max-height 1080 movie.mov
nokren transcribe --model small --language ru --format txt,srt --download-model talk.mp4
nokren link clean 'https://youtu.be/dQw4w9WgXcQ?si=abc&t=138'  # → https://youtu.be/dQw4w9WgXcQ?t=138
pbpaste | nokren link clean --json --copy
```

Result paths go to stdout, one per line; progress and errors go to stderr. Exit status 1 if any job failed. SIGINT or SIGTERM cancels the running jobs (their ffmpeg/yt-dlp processes stop, no partial file is left) and exits 130 or 143.

`nokren link clean` prints one line per input (the cleaned link, or the input unchanged), or one JSON object per line with `--json` (`original`, `cleaned`, `status`: cleaned/clean/skipped/invalid, `removed`, `unwrapped`, `warnings`). It makes no network requests. Exit 0 when every input was a web link, 1 when one wasn't, 2 on a usage error.

`nokren doc` converts PDFs on-device and lets agents read them in parts:

```sh
nokren doc convert --preset agent --to ~/Notes manual.pdf   # → "manual Markdown/" with index, chunks and figures in assets/
nokren doc inspect --json manual.pdf                        # pages, OCR pages, tokens, warnings
nokren doc sections manual.pdf                              # chunk ids, pages, tokens, heading path
nokren doc read --section s0012 manual.pdf                  # one section, starting with its page marker
```

Exit status: 1 conversion failed, 2 usage, 3 password needed or wrong, 4 no such section or page.

## agents

### Agent Skill

`skills/nokren` teaches coding agents every `nokren` command: downloads, images, audio and video, transcription, PDFs (inspect, sections, read with page citations) and link cleaning, with the rules for untrusted content, collisions and failures. `SKILL.md` is short; details live in `skills/nokren/references/`. Put `nokren` on PATH (`swift build -c release`, then copy or link `.build/release/nokren`), then link the skill where the agent looks for skills:

```sh
ln -s "$PWD/skills/nokren" ~/.claude/skills/nokren          # Claude Code (all projects); or <project>/.claude/skills/
ln -s "$PWD/skills/nokren" <project>/.agents/skills/nokren  # Codex and OpenCode
```

Checked on 2026-11-23 with Claude Code 2.1.316, Codex CLI 0.166 and OpenCode 1.19.5 on one task covering an image, audio extraction, a transcript, a PDF section with its page and a link, outputs verified by file. Codex and OpenCode used the skill from `.agents/skills`. Claude Code used it only when its skill listing had room for the description: with 134 skills installed it lists some, `nokren` included, by name alone and the model doesn't pick it. In Codex's `workspace-write` sandbox HEIC/AVIF conversion and transcription can't run (no IOSurface access); both fail with an error that says so instead of a blank image or a crash.

`skills/nokren-pdf` is the earlier PDF-only skill, kept working for existing links. Don't install both.

### MCP server

`nokren mcp serve --root DIR` is a local MCP server (stdio) for agents: link cleaning, downloads, image, audio and video conversion, transcription, PDF conversion and section reading, with jobs, cancellation and access limited to the given folders. It speaks MCP 2026-07-28 and the 2025-11-25, 2025-06-18 and 2025-03-26 handshake. Client setup, tools and the access policy: [docs/mcp.md](docs/mcp.md).

```sh
claude mcp add --scope project nokren -- nokren mcp serve --root "$PWD"   # Claude Code
codex mcp add nokren -- nokren mcp serve --root "$PWD"                    # Codex
node scripts/mcp-e2e/run.mjs [--network]                                  # end-to-end check in a temporary folder
```

## layout

```text
nokren/
├── App/                      SwiftUI app: window, menu bar, Finder Services, browser bridge
├── Sources/
│   ├── NokrenCore/           operations, job queue, settings, history; no UI
│   ├── nokren/               CLI
│   ├── NokrenMCP/            MCP server: stdio JSON-RPC, tools, access policy
│   ├── NokrenBridge/         browser protocol, URL policy, socket server, host manifests
│   ├── nokren-browser-host/  native messaging relay
│   └── CGPDFShim/            C content-stream scanner for PDF figures
├── Extension/                Firefox / Chromium extension
├── skills/                   Agent Skills (nokren, nokren-pdf)
├── scripts/                  release build and verify, end-to-end checks
├── Vendored/libwebp/         libwebp 1.6.0, built with -O3
└── Tests/                    Swift Testing + XCTest
```

## docs worth opening

- [Architecture](docs/architecture.md): operation flow, file-safety rules, download staging
- [Browser extension](docs/browser-extension.md): protocol, security boundary, verification
- [MCP server](docs/mcp.md): protocol versions, tools, access policy, jobs, client setup
- [Privacy](docs/privacy.md): what is stored and every network connection
- [Distribution](docs/distribution.md): release build, signing, what is verified
- [Research](docs/research.md): reference projects and the decisions they led to
- [Dependencies](docs/dependencies.md): licenses

<div align="center">
  <img src="./Artwork/AppIcon/Nokren-icon.svg" alt="" width="26" />
  <br><br>
  <code>FILES IN &lt;-&gt; FILES OUT</code>
  <br><br>
  <sub>originals stay where they were.</sub>
</div>
