# MCP server

`nokren mcp serve [--root DIR]... [--max-model-download-mb N]` runs a Model Context Protocol server on stdin/stdout for coding agents. It is the `nokren` CLI process: the same `JobSpec`s, `JobEngine`, `JobQueue`, document cache and link rules as the CLI and the app, no second implementation of any operation. Source: `Sources/NokrenMCP`.

No network listener, no use of the browser bridge socket, no telemetry. The only network traffic is what a tool inherently needs: `nokren_download_media`, and a transcription model download the call explicitly allowed.

## Protocol

Hand-written JSON-RPC over newline-delimited stdio, no dependency. The official Swift SDK was not used: the server needs five methods, the 2026-07-28 revision changed the base protocol (stateless, per-request `_meta`, `server/discover`), and the installed clients still speak the older handshake, so the server has to serve both eras itself either way.

| Era | Versions | How a client gets it |
|---|---|---|
| Modern | `2026-07-28` | Every request carries `_meta["io.modelcontextprotocol/protocolVersion"]` and `…/clientCapabilities`. Results carry `resultType: "complete"` and `_meta["io.modelcontextprotocol/serverInfo"]`. `server/discover` lists versions, capabilities and instructions. |
| Legacy | `2025-11-25`, `2025-06-18`, `2025-03-26` | `initialize` (the client's version if listed, otherwise `2025-11-25`), then requests without `_meta` for the rest of the process. |

Live runs on 2026-11-23, each with a temporary root and configuration passed on the command line (no personal config changed): Claude Code 2.1.316 (`--mcp-config --strict-mcp-config`), Codex CLI 0.166 (`codex exec -s workspace-write -c mcp_servers.nokren…`) and OpenCode 1.19.5 (`OPENCODE_CONFIG`, model `opencode/deepseek-v4.1-flash-free`, as the configured provider had no balance) each called `nokren_capabilities` and converted a HEIC to a correct 256×192 WebP. Under Codex `workspace-write` the server reported `transcription_available: true`: Codex starts MCP servers outside its command sandbox, so the IOSurface limits apply to `nokren` run from Codex's shell, not to its MCP tools.

Observed on 2026-11-23 with a logging stub: Claude Code 2.1.316 sends `server/discover` with `2026-07-28` first and falls back to `initialize` `2025-11-25` when that gets no answer; Codex CLI 0.166 sends only `initialize` `2025-06-18`; OpenCode 1.19.5 only `initialize` `2025-11-25`.

- Methods: `server/discover` (modern), `initialize` (legacy), `ping`, `tools/list`, `tools/call`. Anything else is `-32601`. No resources, prompts, subscriptions, logging or tasks extension.
- A modern request with an unknown version gets `-32022` with `data.supported` and `data.requested`. A request with neither `_meta` nor a prior `initialize` gets `-32602` naming the supported versions.
- `ping` is answered before `initialize` too. An id still in use is refused; the id of a cancelled request is free again at once (it never gets a response).
- Errors: malformed JSON `-32700` (id null); a batch, a null id or a missing method `-32600`; an id still in use `-32600`; more than 32 open requests `-32603`; unknown tool `-32602`. Invalid tool arguments, refused paths and failed operations are tool results with `isError: true`, so the model can correct itself.
- Requests run concurrently. `notifications/cancelled` cancels the request's task and no response is sent for it. A cancelled start call that hadn't returned its job id yet also cancels the job (nobody could ask for it).
- stdout carries protocol messages only: the server writes to a private duplicate of fd 1 and points fd 1 at /dev/null, because libraries and child processes may print. stderr likewise goes to /dev/null unless `NOKREN_DEBUG=1`; the server's own lines (roots at start, the shutdown reason) go to a private duplicate. Tool arguments, URLs and file contents are never logged.
- Lines over 4 MB are discarded without buffering and answered with `-32700`.

## Tools

| Tool | Does | Returns |
|---|---|---|
| `nokren_capabilities` | Roots, installed yt-dlp/ffmpeg/JS runtime/sandbox, downloaded models and the speaker model, `transcription_available` (false inside a sandbox without IOSurface and on Intel), `model_download_limit_mb`, writable image formats, limits | immediately |
| `nokren_clean_link` | `LinkCleaner` on 1–100 links, optional host exceptions and extra parameters | immediately |
| `nokren_download_media` | `JobSpec.download`, confined like browser links, one item per call (`--playlist-items 1:1`: `--no-playlist` alone still fetches every entry of a link that is only a playlist) | job |
| `nokren_convert_image` | `JobSpec.convertImage` | job |
| `nokren_convert_media` | `JobSpec.convertMedia`, `target` audio or video | job |
| `nokren_transcribe` | `JobSpec.transcribe`; a missing model as the user's policy allows (`ask`: only with `allow_model_download`; `automatic`: without it; `offline`: never). Languages from `TranscriptionLanguages`; `translate_to_english`, `vocabulary`; the finished status carries `language` and, when detected, `language_confidence`. `identify_speakers` (with optional `speaker_count` 1–20 and `speaker_names`) adds speaker labels and `speakers` to the status; the speaker model (`speaker_model` in `nokren_capabilities`) is a second download under the same policy and `allow_model_download`. The finished status carries the first 4,000 characters of the `.txt` (`text`, `text_bytes`, `text_truncated`, `text_next_offset`), since a client limited to these tools can't open files | job |
| `nokren_convert_document` | `JobSpec.convertDocument`, preset fast/balanced/agent | job |
| `nokren_document_sections` | Agent package from the cache (built on first use): pages, warnings, tokens, chunks and sections, 200 chunks per page | ready, or `status: preparing` |
| `nokren_document_read` | `DocumentReader` on a chunk, section or page range, up to 20,000 estimated tokens | Markdown, or `preparing` |
| `nokren_job_status` | One job, or the latest 50 (the list carries no transcript text) | immediately or after `wait_seconds` |
| `nokren_read_output` | A txt/srt/vtt/json/md output of a succeeded job of this server process, by character offset, up to 40,000 characters (default 16,000), files up to 8 MB, opened with `O_NOFOLLOW` so an output replaced by a link after the job isn't read | JSON header (`total_characters`, `next_offset`) and the text as two blocks |
| `nokren_cancel_job` | `JobQueue.cancel` | immediately |

Each tool's `inputSchema` has `additionalProperties: false`, and the server checks arguments against it (types, enums, ranges, lengths, required keys) before anything runs. Results are `structuredContent` plus the same JSON as text; `nokren_document_read` returns a JSON header and the Markdown as two text blocks instead, so the Markdown isn't sent twice. Annotations mark the read-only tools and the one open-world tool (download); clients may use them for approval prompts and must not trust them.

Not exposed: `doc cache clear`, `tools install`, `--copy` (clipboard), PDF passwords (a password would sit in the client's transcript and logs; the error tells the user to run `nokren doc … --password` themselves), articles and PDF links from the browser.

## Access policy

The process that launches the server chooses the roots; the requests that follow are not trusted, because a model that read a hostile page or document sends them.

- Roots: each `--root DIR`, or the folder the server was started in. `/` is never a root. The home folder is a root only when named with `--root`; started there without `--root`, the server refuses to run. Roots inside protected locations are refused.
- Every path argument is resolved with realpath(3) and must be inside a root. Relative paths are relative to the first root; `~` is the home folder. A symlink inside a root that points outside is refused, and so is `..` leading out.
- Protected inside any root: `~/Library` except `~/Library/Mobile Documents` (iCloud Drive), every top-level hidden folder in the home folder (`~/.ssh`, `~/.aws`, `~/.config`, …), `/System`, `/usr`, `/bin`, `/sbin`, `/dev`, `/private/etc`, `/private/var/db`, `/Library/Keychains`. Keychains, browser profiles and cookies all live in these.
- Sources must be regular files: at most 1 GB for images, 2 GB for PDFs; media is unbounded. Image and PDF tools also check the file type.
- Media tools (`convert_media`, `transcribe`) accept only audio and video types and refuse playlists: `.m3u`, `.m3u8`, `.ffconcat`, and any file starting with `#EXTM3U` or `ffconcat`. ffmpeg picks its demuxer from the content, and a concat list (or an HLS playlist) makes it open the files it names, through symlinks or outside the roots, without the path policy seeing them.
- Output folders must be inside a root. A missing folder is created one component at a time below the nearest existing ancestor, which must itself be inside a root; `.` and `..` are refused in the missing part, and each created component is checked to be a real folder, not a link. Default: next to the source; downloads default to the first root.
- Nothing is overwritten or deleted: engines publish with exclusive rename and pick `name 2.ext` on a collision; cancelling removes only the job's own partial output. There is no delete or overwrite tool, so no operation needs a destructive-action approval beyond the client's own tool prompt.
- Download URLs must pass `BridgeURLPolicy.webURL` (public http(s), no user info, no local names or private literals) and run with `fromBrowser: true`: site extractors only, every connection through `EgressGuard` (public addresses only), the process tree under `sandbox-exec`. See browser-extension.md, Downloads and fetches started from the browser.
- `allow_model_download` is set by the model, so it records intent and nothing more; it never overrides the user's download policy from the app (Offline Only refuses even with it; `NokrenTools.modelSettings` reads the app's saved settings per call). The server caps what a call can download at `--max-model-download-mb` (default 1024 MB, so the 3.1 GB Large v3 needs the user to raise it): the catalog size is checked when the call arrives and the Hub's exact total again before the download. Below the cap, what stops a prompt-injected download is the client's tool approval; a user who wants no model downloads should start the server with `--max-model-download-mb 0` or deny `nokren_transcribe` calls that set it. The download also needs the model's size plus 256 MB free on the volume.
- Downloads are one item each, but the size of that item isn't capped; 16 jobs of long 4K videos can fill a disk.
- Remaining gap: a path is checked, then used. A process that can already write inside a root could swap a checked folder for a symlink in between. Such a process has the user's rights already.

## Jobs

- Start tools enqueue a `JobSpec` on the server's own `JobQueue` (network lane 3, local lane half the cores and at least 2; transcriptions one at a time inside `WhisperKitStore`) and wait up to `wait_seconds` (default 10, at most 30) for it to finish. They return the job's status: `queued`, `running` with progress, `succeeded` with output paths and notes, `failed` with the error and the last 20 log lines, or `cancelled`. Outputs are reported only from the engine's `JobOutcome`, after the files are published.
- `nokren_job_status` with `wait_seconds` returns as soon as the job finishes: waiters sleep and are woken by `JobQueue.onFinish` or the cancel call, so nothing polls.
- Limits: 16 queued or running jobs; the 100 most recent finished jobs are kept, older ones dropped from the list (their files stay). A cancelled job leaves the count at once while its processes take up to 5 s to stop, so for those seconds more processes can run than the limit, and its hidden `.nokren-*` temp file may still exist when `nokren_cancel_job` returns.
- Job ids are UUIDs, valid only in this server process. Nothing about jobs is persisted (not in the app's history either). A client that restarts the server gets "No job …" for old ids and is told to check the output folder.
- Document tools don't use jobs. The agent package is built by a task shared per PDF path (at most 4 at once); a call that stops waiting leaves it running and the next call picks it up or finds the package in the cache.
- Client termination: when stdin closes, or on SIGINT/SIGTERM, the server stops accepting work, cancels every open request, every job and every package build, waits for the jobs' processes to exit and the builds to remove their staging folders (ProcessRunner: SIGINT, then SIGKILL of the tree after 5 s), and exits 0; after 15 s it exits 1 regardless. Unfinished jobs are lost and leave no partial files; finished outputs stay. A SIGKILL can't be handled: running ffmpeg/yt-dlp children may then outlive the server and leave a hidden `.nokren-*` temp file.
- Idle: one thread blocked in read(2) on stdin; no timers. Measured (debug build, 2026-11-23): 9.8 MB resident, 0.02 s CPU in the first 12 s, 3 threads; it exits at once when stdin closes.
- A client that stops reading stdout blocks the server's writes once the pipe is full; shutdown then runs into the 15 s limit and exits 1.
- `error` and `log_tail` of a failed job are ffmpeg's or yt-dlp's own output and can name folders outside the roots (the download staging folder, the document cache). `error` is cut at 2,000 characters and each of the 20 log lines at 500.
- Response sizes: a status holds at most a 4,000-character preview read from the head of the transcript, the job list none, and the rest comes through `nokren_read_output` in pages that split only between whole characters. Full text in every status would put up to 64 KB per job, about 3 MB for a list of 50, into the client's context. `nokren_read_output` reads only files listed in a succeeded job's outputs: a general reader of files in the roots would let a prompt-injected call read secrets and pass them to `nokren_download_media` in a URL.

## Clients

None of these is configured automatically. Each command below changes the client's own configuration and is the user's to run.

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

Pass `--root` explicitly: the folder a client starts servers in is the client's choice. Tool calls take time (a transcription can take minutes), but every call returns within 30 s plus the work of one request, so default client timeouts (Codex: 60 s) are enough.

## Tests

- `MCPTests.swift`: protocol eras, version errors, malformed input, cancellation without a response; the access policy (links out of a root, `..`, protected folders under a home root, folder creation); jobs with a gated runner (wake on completion, cancel, a cancelled start call, the job limit, argument validation, model download consent and the download limit, transcript previews and paged reads that reassemble the file, bounded failure logs, PDF sections and reads).
- `scripts/mcp-e2e/run.mjs`: an independent client (no SDK) against the real binary in a temporary root: both eras, every tool on real files with outputs checked by sips/ffprobe, a paged read of the transcript, collisions, missing input, bad URL, paths outside the root, concurrent jobs, cancelling a long conversion, the client closing stdin mid-job, SIGTERM mid-job, the CLI's own SIGTERM handling; `--network` adds a YouTube download.
