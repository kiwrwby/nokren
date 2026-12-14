# MCP server

`nokren mcp serve [--root DIR]... [--max-model-download-mb N]` runs a Model Context Protocol server on stdin/stdout. It is the `nokren` CLI process: the same `JobSpec`s, `JobEngine`, `JobQueue`, document cache and link rules as the CLI and the app. Source: `Sources/NokrenMCP`.

No network listener, no use of the browser bridge, no telemetry. The only network traffic is `nokren_download_media` and a model download the call allowed.

## Protocol

Hand-written JSON-RPC over newline-delimited stdio, no SDK. It serves both protocol eras, because the 2026-07-28 revision is stateless and installed clients still speak the older handshake.

| Era | Versions | How a client gets it |
|---|---|---|
| Modern | `2026-07-28` | Every request carries `_meta["io.modelcontextprotocol/protocolVersion"]` and `…/clientCapabilities`. Results carry `resultType: "complete"` and `_meta["io.modelcontextprotocol/serverInfo"]`. `server/discover` lists versions, capabilities and instructions. |
| Legacy | `2025-11-25`, `2025-06-18`, `2025-03-26` | `initialize` (the client's version if listed, otherwise `2025-11-25`), then requests without `_meta`. |

Claude Code tries `server/discover` and falls back to `initialize`; Codex and OpenCode send only `initialize`.

- Methods: `server/discover`, `initialize`, `ping` (also before `initialize`), `tools/list`, `tools/call`. Anything else is `-32601`. No resources, prompts, subscriptions or logging.
- Version errors: an unknown modern version gets `-32022` with `data.supported` and `data.requested`; neither `_meta` nor a prior `initialize` gets `-32602`.
- Other errors: malformed JSON `-32700` (id null); a batch, a null id, a missing method or an id still in use `-32600`; more than 32 open requests `-32603`; unknown tool `-32602`. Bad arguments, refused paths and failed operations are tool results with `isError: true`, so the model can correct itself.
- Requests run concurrently. `notifications/cancelled` cancels the request, which then gets no response and frees its id. A cancelled start call that hadn't returned its job id also cancels the job.
- stdout carries protocol messages only: the server writes to a private copy of fd 1 and points fd 1 at /dev/null, because libraries and children print. stderr goes to /dev/null too unless `NOKREN_DEBUG=1`. Tool arguments, URLs and file contents are never logged.
- Lines over 4 MB are discarded without buffering and answered with `-32700`.

## Tools

| Tool | Does | Returns |
|---|---|---|
| `nokren_capabilities` | Roots, installed yt-dlp/ffmpeg/JS runtime/sandbox, models and the speaker model, `transcription_available` (false on Intel and in sandboxes without IOSurface), `model_download_limit_mb`, `transcription_download_policy`, `transcription_languages`, writable image formats, limits | immediately |
| `nokren_clean_link` | `LinkCleaner` on 1–100 links, optional host exceptions and extra parameters | immediately |
| `nokren_download_media` | `JobSpec.download`, confined like browser links, one item per call (`--playlist-items 1:1`; `--no-playlist` alone still fetches every entry of a playlist-only link) | job |
| `nokren_convert_image` | `JobSpec.convertImage` | job |
| `nokren_convert_media` | `JobSpec.convertMedia`, `target` audio or video | job |
| `nokren_transcribe` | `JobSpec.transcribe`; `language`, `translate_to_english`, `vocabulary`, `identify_speakers` with optional `speaker_count` (1–20) and `speaker_names`, `allow_model_download`. The finished status carries `language`, `language_confidence` when detected, `speakers`, and the first 4,000 characters of the `.txt` (`text`, `text_bytes`, `text_truncated`, `text_next_offset`) | job |
| `nokren_convert_document` | `JobSpec.convertDocument`, preset fast/balanced/agent | job |
| `nokren_document_sections` | Agent package from the cache, built on first use: pages, warnings, tokens, chunks and sections, 200 chunks per page | ready, or `status: preparing` |
| `nokren_document_read` | A chunk, section or page range, up to 20,000 estimated tokens | Markdown, or `preparing` |
| `nokren_job_status` | One job, or the latest 50 (without transcript text) | immediately or after `wait_seconds` |
| `nokren_read_output` | A txt/srt/vtt/json/md output of a succeeded job of this process, by character offset, up to 40,000 characters (default 16,000), files up to 8 MB, opened with `O_NOFOLLOW` | JSON header (`total_characters`, `next_offset`) and the text |
| `nokren_cancel_job` | `JobQueue.cancel` | immediately |

Every `inputSchema` has `additionalProperties: false`, and arguments are checked against it (types, enums, ranges, lengths, required keys) before anything runs. Results are `structuredContent` plus the same JSON as text; `nokren_document_read` and `nokren_read_output` return a JSON header and the text as two blocks instead. Annotations mark the read-only tools and the one open-world tool (download); clients may show them and must not trust them.

Not exposed: `doc cache clear`, `tools install`, clipboard copy, PDF passwords (a password would sit in the client's transcript; the error tells the user to run `nokren doc … --password`), articles and PDF links from the browser.

## Access policy

The process that launches the server chooses the roots. Requests that follow are untrusted: a model that read a hostile page sends them.

- Roots: each `--root DIR`, or the folder the server was started in. `/` is never a root. The home folder is a root only when named with `--root`; started there without `--root`, the server refuses to run. Roots inside protected locations are refused.
- Every path is resolved with realpath(3) and must be inside a root. Relative paths start at the first root; `~` is the home folder. A symlink or `..` leading out is refused.
- Protected inside any root: `~/Library` except `~/Library/Mobile Documents` (iCloud Drive), every hidden top-level folder of the home (`~/.ssh`, `~/.aws`, `~/.config`, …), `/System`, `/usr`, `/bin`, `/sbin`, `/dev`, `/private/etc`, `/private/var/db`, `/Library/Keychains`.
- Sources must be regular files: at most 1 GB for images, 2 GB for PDFs; media is unbounded. Image and PDF tools also check the file type.
- Media tools accept only audio and video, and refuse `.m3u`, `.m3u8`, `.ffconcat` and anything starting with `#EXTM3U` or `ffconcat`: ffmpeg picks its demuxer from the content, and a concat list or HLS playlist would make it open files outside the roots.
- Output folders must be inside a root. A missing folder is created one component at a time below an existing ancestor inside a root, without `.` or `..`, each checked to be a real folder. Default: next to the source; downloads go to the first root.
- Nothing is overwritten or deleted: collisions get `name 2.ext`, cancelling removes only the job's own partial output, and there is no delete tool.
- Download URLs must pass `BridgeURLPolicy.webURL` and run like browser downloads: site extractors only, every connection through `EgressGuard`, the process tree under `sandbox-exec` (browser-extension.md).
- `allow_model_download` comes from the model, so it is intent only. The user's policy decides: Offline Only refuses even with it, Always Ask needs it, Automatic doesn't. `--max-model-download-mb` (default 1024, so Large v3 needs the user to raise it) caps a call's download, checked on arrival and again against the Hub's exact total. Below the cap, the client's tool approval is what stops a prompt-injected download; `--max-model-download-mb 0` turns downloads off. The download also needs its size plus 256 MB free.
- Downloads are one item each, but the item's size isn't capped: 16 long 4K videos can fill a disk.
- A path is checked, then used. A process that can already write inside a root could swap a checked folder for a symlink in between; it has the user's rights anyway.

## Jobs

- Start tools enqueue a `JobSpec` on the server's own `JobQueue` and wait up to `wait_seconds` (default 10, at most 30). The status is `queued`, `running` with progress, `succeeded` with output paths and notes, `failed` with the error and the last 20 log lines, or `cancelled`. Outputs are reported only after they are published.
- `nokren_job_status` with `wait_seconds` returns as soon as the job finishes; waiters are woken by the queue, nothing polls.
- 16 queued or running jobs at most; the 100 most recent finished ones are kept. A cancelled job frees its place at once while its processes take up to 5 s to stop, and its hidden `.nokren-*` folder may still exist when `nokren_cancel_job` returns.
- Job ids are valid only in this process. Nothing is persisted, not even in the app's history; after a restart old ids answer "No job …".
- Document tools don't use jobs: a package build is shared per PDF (at most 4 at once), and a call that stops waiting leaves it running for the next call.
- When stdin closes, or on SIGINT/SIGTERM, the server stops taking work, cancels every request, job and build, waits for their processes and staging cleanup, and exits 0; after 15 s it exits 1. Unfinished jobs leave no partial files. A SIGKILL can't be handled, so children may outlive the server; the next run's recovery removes their folders.
- Idle, the server is one thread blocked in read(2), no timers.
- A client that stops reading stdout blocks the server's writes; shutdown then hits the 15 s limit.
- `error` (cut at 2,000 characters) and `log_tail` (20 lines of 500) are ffmpeg's or yt-dlp's own output and can name folders outside the roots.
- Transcript text reaches the client only as a 4,000-character preview and through `nokren_read_output`, in pages that split between whole characters. It reads only files a succeeded job produced: a general reader would let a prompt-injected call read secrets and pass them to `nokren_download_media` in a URL.

## Clients

Nothing is configured automatically. Each command changes the client's own configuration and is the user's to run.

```sh
# Claude Code: this project only (.mcp.json), or --scope user for all projects
claude mcp add --scope project nokren -- nokren mcp serve --root "$PWD"

# Codex CLI (~/.codex/config.toml)
codex mcp add nokren -- nokren mcp serve --root "$PWD"
```

OpenCode, in `opencode.json`:

```json
{ "mcp": { "nokren": { "type": "local", "command": ["nokren", "mcp", "serve", "--root", "/path/to/project"] } } }
```

Pass `--root` explicitly: the folder a client starts servers in is its choice. Every call returns within 30 s plus one request's work, so default client timeouts (Codex: 60 s) are enough. Codex starts MCP servers outside its command sandbox, so transcription works through MCP even where `nokren transcribe` from Codex's shell can't.

## Tests

- `MCPTests.swift`: protocol eras, errors, cancellation, the access policy, jobs with a gated runner, model consent and limits, transcript previews and paged reads, PDF sections and reads.
- `node scripts/mcp-e2e/run.mjs [path/to/nokren] [--network]`: an independent client against the real binary in a temporary root: both eras, every tool on real files, collisions, refused paths, concurrent jobs, cancel, stdin closing and SIGTERM mid-job; `--network` adds a YouTube download.
