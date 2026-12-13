# Installing Nokren for agents

Requires macOS 26 or later on Apple silicon or Intel. Transcription needs Apple silicon: on Intel `nokren transcribe` exits 2 with an error and `nokren_capabilities` reports `transcription_available: false`.

## The `nokren` command

The Nokren app carries it: `/Applications/Nokren.app/Contents/Helpers/nokren` (the Homebrew cask links it onto PATH). Without the app, build it from the Nokren repository with Swift 6 (Xcode 27):

```bash
swift build -c release
ln -s "$PWD/.build/release/nokren" /usr/local/bin/nokren   # or any folder on PATH
nokren tools                                                # shows what was found
```

## Optional dependencies

| Needed for | Install | Check |
|---|---|---|
| `download` | yt-dlp: `nokren tools install` (downloads the official build into `~/Library/Application Support/Nokren/bin` and verifies its SHA-256) | `nokren tools` → `yt-dlp: …` |
| `download` (merging), `audio`, `video`, `transcribe` | ffmpeg: `brew install ffmpeg` | `nokren tools` → `ffmpeg: …` |
| Some YouTube formats | A JavaScript runtime (deno or node) on PATH or in Homebrew | `nokren tools` → `js runtime: …` |
| `transcribe` | A Whisper model, once: `--download-model` (150 MB to 3.1 GB from huggingface.co) | `ls ~/Library/Application\ Support/Nokren/models` |
| `transcribe --speakers` | The speaker model, once: `nokren models download speakers` (~12 MB from huggingface.co) | `nokren models` → `speakers` |

Images (`convert`), PDFs (`doc`) and links (`link clean`) need nothing else and work offline.

Ask the user before installing any of these: each is a download, and `brew install` changes their system.

## The skill

Link or copy `skills/nokren` where the agent looks for skills:

```bash
ln -s "$PWD/skills/nokren" ~/.claude/skills/nokren             # Claude Code, all projects
ln -s "$PWD/skills/nokren" <project>/.claude/skills/nokren      # Claude Code, one project
ln -s "$PWD/skills/nokren" ~/.agents/skills/nokren              # Codex and OpenCode, all projects
ln -s "$PWD/skills/nokren" <project>/.agents/skills/nokren      # Codex and OpenCode, one project
```

`skills/nokren-pdf` is the older, PDF-only skill. It still works, but don't install both: remove the `nokren-pdf` link when you add `nokren`.

## The MCP server

`nokren mcp serve --root DIR` exposes the same operations as MCP tools, with jobs, cancellation and an access policy limited to the given folders. Connecting it changes the client's configuration, so the user runs one of these:

```bash
claude mcp add --scope project nokren -- nokren mcp serve --root "$PWD"   # Claude Code, this project
codex mcp add nokren -- nokren mcp serve --root "$PWD"                    # Codex
```

OpenCode: add `"mcp": {"nokren": {"type": "local", "command": ["nokren", "mcp", "serve", "--root", "/path/to/project"]}}` to `opencode.json`. Using the tools: [mcp.md](mcp.md).
