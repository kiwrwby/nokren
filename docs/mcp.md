# MCP server

**english** / [русский](mcp.ru.md) · [nokren](../README.md)

`nokren mcp serve [--root DIR]... [--max-model-download-mb N]` runs a local Model Context Protocol server over stdio. It uses the same engines, document cache and link rules as the app, with its own queue. It opens no listening port. Only media and model downloads need network access.

## Clients

[Install the CLI](distribution.md#installing), then run the command for your client **from the folder you want to share**. The shell expands `$PWD` when you register the server. Repeat `--root` to allow more folders.

```sh
# Claude Code: this project only (.mcp.json), or --scope user for all projects
claude mcp add --scope project nokren -- nokren mcp serve --root "$PWD"

# Codex CLI (~/.codex/config.toml)
codex mcp add nokren -- nokren mcp serve --root "$PWD"
```

For OpenCode, add the server to `opencode.json` and replace `/path/to/project`.

```json
{ "mcp": { "nokren": { "type": "local", "command": ["nokren", "mcp", "serve", "--root", "/path/to/project"] } } }
```

Check `nokren_capabilities` first. It reports the actual roots, available tools, models and download policy. To block model downloads for this server, add `--max-model-download-mb 0`.

HEIC, AVIF and transcription need IOSurface access. A client may run the MCP server outside its shell sandbox, so check the server's capabilities separately.

## Tools

| Tool | Operation | Returns |
|---|---|---|
| `nokren_capabilities` | Roots, installed yt-dlp/ffmpeg/JS runtime/sandbox, models and the speaker model, `transcription_available` (false on Intel and in sandboxes without IOSurface), `model_download_limit_mb`, `transcription_download_policy`, `transcription_languages`, writable image formats, limits | immediately |
| `nokren_clean_link` | Clean 1–100 URLs with optional host exceptions and extra parameters | immediately |
| `nokren_download_media` | Download one item per call (`--playlist-items 1:1`) under the browser download restrictions | job |
| `nokren_convert_image` | Convert or resize an image | job |
| `nokren_convert_media` | Extract audio or convert media (`target` audio or video) | job |
| `nokren_transcribe` | Transcribe with `language`, `translate_to_english`, `vocabulary`, `identify_speakers` with optional `speaker_count` (1–20) and `speaker_names`, `allow_model_download`. See [Jobs](#jobs) for output fields. | job |
| `nokren_convert_document` | Convert PDF to Markdown (`fast`, `balanced` or `agent`) | job |
| `nokren_document_sections` | Agent package from the cache, built on first use: pages, warnings, tokens, chunks and sections, 200 chunks per page | ready, or `status: preparing` |
| `nokren_document_read` | A chunk, section or page range, up to 20,000 estimated tokens | Markdown, or `preparing` |
| `nokren_job_status` | One job, or the latest 50 (without transcript text) | immediately or after `wait_seconds` |
| `nokren_read_output` | Read TXT, SRT, VTT, JSON or Markdown by character offset. Files up to 8 MiB, 16,000 characters per call by default (40,000 max). | JSON header (`total_characters`, `next_offset`) and the text |
| `nokren_cancel_job` | Cancel a queued or running job | immediately |

The server validates each call against its `inputSchema` and rejects unknown keys. Most results include `structuredContent` and the same JSON as text. `nokren_document_read` and `nokren_read_output` return a JSON header and text in separate blocks. Tool annotations are hints only.

The server doesn't install tools, clear caches, write to the clipboard, accept PDF passwords or expose the browser's article and PDF fetchers. Use the app for protected PDFs to keep passwords out of the client transcript.

## Jobs

1. Start an operation. The server waits up to `wait_seconds` (default 10, maximum 30) and returns a `job_id` and `state`.
2. Poll `nokren_job_status` with the ID, or pass it to `nokren_cancel_job` to stop. Status calls return immediately unless you set `wait_seconds`. Omit the ID to list the latest 50 jobs without transcript text.
3. Read output paths after `succeeded`. A transcript can include `language`, detected `language_confidence`, `speakers` and up to 4,000 characters of its TXT output. If `text_truncated` is true, use `text_next_offset` as the first offset for `nokren_read_output`. Follow `next_offset` for subsequent pages. Offsets count characters. `text_bytes` gives the file size in bytes.

Jobs go from `queued` to `running` with progress, then `succeeded`, `failed` or `cancelled`. Only published files appear in the results. Failures can include `error` (2,000 characters) and `log_tail` (20 lines of 500 characters). Tool logs may mention paths outside the roots.

The server allows 16 active jobs and keeps the last 100 finished jobs in memory. IDs expire with the process. Jobs never enter app history. Cancellation frees a slot immediately, but child processes and their `.nokren-*` folders can take another five seconds to disappear.

PDF reads share one package build per source, up to four builds at once. If a read returns `preparing`, repeat the call. The build continues between calls.

## Access policy

The launcher sets the roots. The server treats requests as untrusted, including instructions from pages and documents.

- Roots: each `--root DIR`, or the folder the server was started in. `/` is never a root. The home folder is a root only when named with `--root`; started there without `--root`, the server refuses to run. Roots inside protected locations are refused.
- Every path is resolved with realpath(3) and must be inside a root. Relative paths start at the first root; `~` is the home folder. A symlink or `..` leading out is refused.
- Protected inside any root: `~/Library` except `~/Library/Mobile Documents` (iCloud Drive), every hidden top-level folder of the home (`~/.ssh`, `~/.aws`, `~/.config`, …), `/System`, `/usr`, `/bin`, `/sbin`, `/dev`, `/private/etc`, `/private/var/db`, `/Library/Keychains`.
- Sources must be regular files: at most 1 GiB for images, 2 GiB for PDFs; media is unbounded. Image and PDF tools also check the file type.
- Media tools accept only audio and video, and refuse `.m3u`, `.m3u8`, `.ffconcat` and anything starting with `#EXTM3U` or `ffconcat`: ffmpeg can follow references in these files outside the roots.
- Output folders must be inside a root. A missing folder is created one component at a time below an existing ancestor inside a root, without `.` or `..`, each checked to be a real folder. Default: next to the source; downloads go to the first root.
- Nothing is overwritten or deleted: collisions get `name 2.ext`, cancelling removes only the job's own partial output, and there is no delete tool.
- `nokren_read_output` reads only text outputs of successful jobs in this process. It opens the final path with `O_NOFOLLOW` and checks the same descriptor before reading.
- Path checks and subsequent use are separate. A process with write access inside a root could swap a checked folder for a symlink in between.

### Downloads

Media URLs pass `BridgeURLPolicy.webURL`. Downloads use site-specific extractors, `EgressGuard` and `sandbox-exec` under the [browser policy](browser-extension.md#downloads-and-fetches-started-from-the-browser). Each call fetches one item. There's no byte cap on media downloads.

The app's model policy applies to every call. **Offline Only** blocks downloads. **Always Ask** requires `allow_model_download: true`. **Automatic** allows a missing model to download without the flag. An agent can set the flag itself. Use client approvals to control what it requests.

`--max-model-download-mb` defaults to 1024. The server checks each missing model separately against the cap. For Whisper models, it checks the exact Hub size again before downloading. Allow another 256 MB of free space.

## Protocol

[NokrenMCP](../Sources/NokrenMCP) reads one JSON-RPC message per line. It accepts both stateless requests and the older handshake.

| Era | Versions | How a client gets it |
|---|---|---|
| Modern | `2026-07-28` | Every request carries `_meta["io.modelcontextprotocol/protocolVersion"]` and `…/clientCapabilities`. Results carry `resultType: "complete"` and `_meta["io.modelcontextprotocol/serverInfo"]`. `server/discover` lists versions, capabilities and instructions. |
| Legacy | `2025-11-25`, `2025-06-18`, `2025-03-26` | `initialize` (the client's version if listed, otherwise `2025-11-25`), then requests without `_meta`. |

In client tests, Claude Code tried `server/discover` before `initialize`. Codex and OpenCode used `initialize`.

- Methods: `server/discover`, `initialize`, `ping` (also before `initialize`), `tools/list`, `tools/call`. Anything else is `-32601`. No resources, prompts, subscriptions or logging.
- Version errors: an unknown modern version gets `-32022` with `data.supported` and `data.requested`; neither `_meta` nor a prior `initialize` gets `-32602`.
- Other errors: malformed JSON `-32700` (id null); a batch, a null id, a missing method or an id still in use `-32600`; more than 32 open requests `-32603`; unknown tool `-32602`. Bad arguments, refused paths and failed operations are tool results with `isError: true`, so the model can correct itself.
- Requests run concurrently. `notifications/cancelled` cancels the request, which then gets no response and frees its id. A cancelled start call that hadn't returned its job id also cancels the job.
- stdout carries protocol messages only: the server writes to a private copy of fd 1 and points fd 1 at /dev/null, because libraries and children print. stderr goes to /dev/null too unless `NOKREN_DEBUG=1`. Tool arguments, URLs and file contents are never logged.
- Lines over 4 MiB are discarded without buffering and answered with `-32700`.

### Shutdown

Closing stdin, SIGINT or SIGTERM stops new requests and cancels pending calls, jobs and package builds. The server waits for child processes and cleanup, then exits 0. After 15 seconds it exits 1, including when the client has stopped reading stdout. SIGKILL can leave children running. The next launch checks their [temporary folders](architecture.md#temporary-folders-and-crash-recovery).

## Tests

- `MCPTests.swift`: protocol eras, errors, cancellation, the access policy, jobs with a gated runner, model consent and limits, transcript previews and paged reads, PDF sections and reads.
- `node scripts/mcp-e2e/run.mjs [path/to/nokren] [--network]`: an independent client against the real binary in a temporary root: both eras, every tool on real files, collisions, refused paths, concurrent jobs, cancel, stdin closing and SIGTERM mid-job; `--network` adds a YouTube download.
