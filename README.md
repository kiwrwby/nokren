# Nokren

Local-first macOS multitool: download video and audio with yt-dlp, convert and compress images, convert media with ffmpeg, transcribe speech on-device with WhisperKit. No accounts, no telemetry, nothing leaves the Mac except the downloads you ask for.

Requires macOS 26+. Development: Xcode 27, Swift 6, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## Build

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

## CLI

```sh
nokren tools install            # fetch yt-dlp, verify SHA-256
nokren download --max-height 1080 --to ~/Movies URL...   # H.264/AAC MP4; --no-compatible for VP9/AV1
nokren download --audio --audio-format mp3 URL
nokren convert --format webp --quality 80 --max-size 2560 photos/*.heic
nokren audio --format mp3 --quality 192 clips/*.mp4
nokren video --format mkv --codec hevc --max-height 1080 movie.mov
nokren transcribe --model small --language ru --format txt,srt --download-model talk.mp4
nokren link clean 'https://youtu.be/dQw4w9WgXcQ?si=abc&t=42'   # → https://youtu.be/dQw4w9WgXcQ?t=42
pbpaste | nokren link clean --json --copy
```

Result paths go to stdout, one per line; progress and errors go to stderr. Exit status 1 if any job failed. SIGINT or SIGTERM cancels the running jobs (their ffmpeg/yt-dlp processes stop, no partial file is left) and exits 130 or 143.

`nokren doc` converts PDFs on-device and lets agents read them in parts:

```sh
nokren doc convert --preset agent --to ~/Notes manual.pdf   # → "manual Markdown/" with index, chunks and figures in assets/
nokren doc inspect --json manual.pdf                        # pages, OCR pages, tokens, warnings
nokren doc sections manual.pdf                              # chunk ids, pages, tokens, heading path
nokren doc read --section s0012 manual.pdf                  # one section, starting with its page marker
```

Exit status: 1 conversion failed, 2 usage, 3 password needed or wrong, 4 no such section or page.

### Agent Skill

`skills/nokren` teaches coding agents every `nokren` command: downloads, images, audio and video, transcription, PDFs (inspect, sections, read with page citations) and link cleaning, with the rules for untrusted content, collisions and failures. `SKILL.md` is short; details live in `skills/nokren/references/`. Put `nokren` on PATH (`swift build -c release`, then copy or link `.build/release/nokren`), then link the skill where the agent looks for skills:

```sh
ln -s "$PWD/skills/nokren" ~/.claude/skills/nokren          # Claude Code (all projects); or <project>/.claude/skills/
ln -s "$PWD/skills/nokren" <project>/.agents/skills/nokren  # Codex and OpenCode
```

Checked on 2026-11-23 with Claude Code 2.1.316, Codex CLI 0.166 and OpenCode 1.19.5 on one task covering an image, audio extraction, a transcript, a PDF section with its page and a link, outputs verified by file. Codex and OpenCode used the skill from `.agents/skills`. Claude Code used it only when its skill listing had room for the description: with 134 skills installed it lists some, `nokren` included, by name alone and the model doesn't pick it. In Codex's `workspace-write` sandbox HEIC/AVIF conversion and transcription can't run (no IOSurface access); both now fail with an error that says so instead of a blank image or a crash.

`skills/nokren-pdf` is the earlier PDF-only skill, kept working for existing links. Don't install both.

### MCP server

`nokren mcp serve --root DIR` is a local MCP server (stdio) for agents: link cleaning, downloads, image, audio and video conversion, transcription, PDF conversion and section reading, with jobs, cancellation and access limited to the given folders. It speaks MCP 2026-07-28 and the 2025-11-25, 2025-06-18 and 2025-03-26 handshake. Client setup, tools and the access policy: [docs/mcp.md](docs/mcp.md).

```sh
claude mcp add --scope project nokren -- nokren mcp serve --root "$PWD"   # Claude Code
codex mcp add nokren -- nokren mcp serve --root "$PWD"                    # Codex
node scripts/mcp-e2e/run.mjs [--network]                                  # end-to-end check in a temporary folder
```

`nokren link clean` prints one line per input (the cleaned link, or the input unchanged), or one JSON object per line with `--json` (`original`, `cleaned`, `status`: cleaned/clean/skipped/invalid, `removed`, `unwrapped`, `warnings`). It makes no network requests. Exit 0 when every input was a web link, 1 when one wasn't, 2 on a usage error.

## Docs

- [Architecture](docs/architecture.md): operation flow, file-safety rules, download staging
- [Research](docs/research.md): reference projects and the decisions they led to
- [Dependencies](docs/dependencies.md): licenses
- [MCP server](docs/mcp.md): protocol versions, tools, access policy, jobs, client setup
- [Backlog](docs/backlog.md)
