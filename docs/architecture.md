# Architecture

**english** / [русский](architecture.ru.md) · [nokren](../README.md)

## Targets

| Target | What it is |
|---|---|
| `NokrenCore` (SwiftPM library) | Operations, backends, job queue, settings, history. No UI. |
| `nokren` (SwiftPM executable) | CLI over `JobEngine`; `nokren mcp serve` runs the MCP server. |
| `NokrenMCP` (SwiftPM library) | [MCP server](mcp.md), stdio JSON-RPC, tools over `JobQueue` and access policy. |
| `Nokren` (Xcode app, generated from `project.yml` by XcodeGen) | SwiftUI shell over `NokrenCore`. |
| `NokrenBridge` (SwiftPM library) | [Browser extension protocol](browser-extension.md), URL policy, Unix socket server, host manifests. Foundation and Security only. |
| `nokren-browser-host` (SwiftPM executable, embedded in `Contents/Helpers`) | Native messaging host: relays browser ⇄ app socket. |
| `NokrenShare` (app extension, embedded in `Contents/PlugIns`) | Share › Nokren. Sandboxed; hands files and links to the app. |

`Nokren.xcodeproj` is generated and git-ignored: run `xcodegen generate` after adding or removing app files.

## Operation flow

The CLI passes a `JobSpec` directly to `JobEngine.run`. The app, MCP server and browser use `JobQueue`. All share the same operations (`.download`, `.convertImage`, `.convertMedia`, `.transcribe`, `.convertDocument`, `.fetchDocument`, `.convertArticle`).

`JobQueue` (`@MainActor @Observable`) owns job state.

- Downloads and conversions run independently. The `network` lane allows three jobs. The `local` lane allows half the core count, with a minimum of two.
- Only one job can hold each `JobResource` (`videoEncode` or `transcription`). Jobs waiting for a resource leave lane slots free for other work.
- Each start increments `Job.attempt`. The queue ignores progress and results from older attempts.
- Progress flows through an `AsyncStream` with a newest-only buffer.
- Cancellation frees the slot immediately. The task stays in `draining` until its processes exit. On confirmed quit, `shutdown()` cancels all jobs and waits for cleanup, including yt-dlp and ffmpeg.

### History and interrupted jobs

`HistoryStore` keeps up to 300 finished jobs in `~/Library/Application Support/Nokren/history.json`. The app saves waiting, running and stopped jobs to `unfinished.json` on queue changes, at most twice a second.

On launch, `restoreUnfinished()` moves interrupted jobs to history for manual retry. Automatic retries could process a changed source or repeat a crash.

- `interruption` is `notStarted`, `unfinished` or `stopped`. Quitting freezes the file before cancelling, so quit jobs count as interrupted, not stopped. Interrupted entries also carry a `failure`, so an older version never shows them as done.
- A finished job is written to `history.json` before it leaves `unfinished.json`; one found in both is finished.
- Interrupted entries have their own limit (1,000), so a large batch doesn't push finished jobs out.
- Retry enqueues the same `JobSpec` and replaces the entry. A missing, unreadable or disconnected source is named (`SourceUnavailable`).
- An entry that doesn't decode is dropped alone. A `history.json` that doesn't parse is copied to `history.unreadable.json` before the next save.
- Limits: a crash within half a second of a change can miss it. A crash between publishing a result and recording it leaves the job as interrupted, and Retry writes a second copy under a free name. The CLI and the MCP server keep no such list.

`SettingsStore` persists `NokrenSettings` as JSON in `UserDefaults` (`settings.v1`). Every field decodes with a default, so new settings never reset saved ones.

## External tools

`Toolchain.discover()` runs before every job and finds `yt-dlp`, `ffmpeg` and a JS runtime (deno, node, bun) in `~/Library/Application Support/Nokren/bin`, then Homebrew paths, then `PATH`. Never persisted. Nokren's own folder wins, so its yt-dlp updates beat a stale Homebrew copy. yt-dlp is installed from its GitHub release and checked against the release's `SHA2-256SUMS`; the GPG signature isn't verified.

`ProcessRunner` takes an argument array (no shell), closes stdin and streams stdout/stderr through `readabilityHandler`. `FileHandle.bytes` isn't used: it serializes blocking reads across handles, so one quiet process stalls every other job's output.

Cancellation sends SIGINT; after 5 s the child and all its descendants get SIGKILL (`proc_listchildpids`). `yt-dlp_macos` is a PyInstaller bootloader with a Python child and that child's ffmpeg, so killing only the bootloader would orphan them. The CLI turns its own SIGINT and SIGTERM into cancellation (`TerminationSignals`), because agents kill commands on timeout. After a SIGKILL of the CLI, ffmpeg runs to its end; see Temporary folders.

yt-dlp runs with `--ignore-config --no-plugin-dirs`, its staging folder as working directory, and `--` before the URL.

## Downloads

yt-dlp can mistake an existing file for a completed download, post-process it and delete it. Nokren gives each request a staging folder at `~/Library/Caches/Nokren/downloads/<sha256 of the request>/`. `Downloader.publish` uses `OutputFile` to move finished files, including subtitles and template subfolders. `.part` files stay behind.

- The staging folder is named by the request's hash, so a retry resumes `.part` files. `StagingLease` holds `flock` on `<name>.lock`; a second run of the same request (this process or the CLI) gets a private `<name>-<random>` folder. yt-dlp inherits the lock, so a folder it still writes to after Nokren died counts as in use.
- The folder goes on success, cancel, and failure when empty. Folders untouched for 7 days that nobody holds are swept at launch, each with its lock file.
- A playlist where some items fail exits non-zero; finished items are still published with a "Some items failed" note.
- Files of one video (`Clip.mp4`, `Clip.en.vtt`) are published with `OutputFile.placeGroup`, so a collision renumbers them together.
- Reported paths are matched through relative subpaths of the staging root, so `/var` vs `/private/var` and on-disk case don't matter.
- Prefer MP4 is on: `--format-sort vcodec:h264,acodec:aac` and `--merge-output-format mp4` pick streams QuickTime plays without re-encoding. A quality cap goes first in the sort, so "Up to 2160p" on YouTube takes 4K VP9 over 1080p H.264, and the outcome names the codec when no H.264 or HEVC arrived.
- File names: `FileNaming` holds the templates Settings offers; anything else is Custom. yt-dlp skips an item whose name is already taken in the staging folder, so the templates without an ID number playlist items.
- Whole Playlist is off by default and chosen per download; settings never restore it.
- Progress: `before_dl` prints `format_id`; the number of `+`-separated parts is the number of streams, and `DownloadProgressTracker` folds stream and playlist position into one fraction.

Links from the browser extension and the MCP server go through `BrowserDownloadSandbox` and `EgressGuard`; see browser-extension.md.

## Transcription

`Transcriber` (`JobSpec.transcribe`, local lane) runs WhisperKit (`argmax-oss-swift`, Core ML) behind the `TranscriptionEngine` protocol. WhisperKit won over FluidAudio and whisper.cpp for its SwiftPM package, Core ML models from the Hub and Russian support.

- Input: with ffmpeg, ffprobe must find an audio stream before the model loads, and video and audio `AVAudioFile` can't open (WebM, Matroska) are extracted by `MediaConverter` into a `TemporaryFolder`. Without ffmpeg, whatever `AVAudioFile` opens (common audio, MP4 and MOV audio tracks) goes straight to WhisperKit; anything else asks for ffmpeg. The source is only read.
- `WhisperKitStore` (actor) runs one transcription at a time with one loaded model, unloaded after 120 s idle. A queued job reports "Waiting"; a cancelled one leaves without ever holding the slot. Loaded models are keyed by path plus device and inode, so a model reinstalled under the same name is loaded afresh.
- Decoding uses VAD chunking with 4 workers: sequential long-form decoding drops whole 30 s windows, and 16 workers cost about 130 MB more for 20% speed.
- `firstTokenLogProbThreshold` is off. It is a WhisperKit addition: a chunk that starts mid-sentence has an unlikely first token, the fallback samples `<|endoftext|>` and the chunk comes back empty.
- Word timestamps are always on. WhisperKit 1.1.1 prefills every window with `<|0.00|>`, so cues after silence were anchored at the window start; word alignment re-derives segment bounds, and speaker labels need word times anyway.
- Clips under 2 s are padded with silence; WhisperKit's chunker yields nothing for them.
- Progress is WhisperKit's `Progress`, capped at 0.95 and monotonic. It often jumps from about 85% to done.
- Cancellation: the decode callback returns `false`. Exports are written into staging and placed with `OutputFile.placeGroup`: all formats get one suffix, all or none.
- Text cleanup drops `<|…|>` tokens, `[BLANK_AUDIO]` and segments made only of subtitle credits Whisper hallucinates over music ("Корректор А.Егорова"). Speech that mentions those words stays; other bracketed markers (`[музыка]`) stay. No speech at all is `TranscriptionError.noSpeech`.
- Exports: TXT (paragraph per segment), SRT, VTT (`&`, `<`, `>` escaped), JSON (`language`, `model`, timed segments). Blank lines inside a segment are collapsed so they can't end a cue.

### Fallback sampling

`FallbackSamplingDecoder` replaces WhisperKit's temperature fallback through `WhisperKitConfig.textDecoder`. WhisperKit still handles temperature zero and sets the thresholds. Four workarounds depend on the pinned `argmax-oss-swift` 1.1.1 implementation.

1. When one token dominates, cumulative probabilities can round to the same Float32 value. `GreedyTokenSampler`'s MLTensor `argsort` path can then draw a near-impossible token. `TopKSampler` samples on the CPU and reads logits through `MLShapedArray` to exclude padding.
2. The `avgLogProb` check averages sampled tokens only. Counting forced prompt tokens and `<|endoftext|>` as zero once let a single word pass for 25 seconds of speech.
3. At the last temperature, Nokren picks the most likely of five samples. WhisperKit keeps a single sample even if it fails. Sampling five at every temperature was about 4× slower.
4. The sampler masks special tokens except timestamps and `<|endoftext|>`. A stray `<|transcribe|>` followed by timestamps could otherwise move the seek position past the chunk. `detectLanguage` is unchanged.

Repeated speech can still fail the compression-ratio check. In `testRepetitiveMonologueStress` (opt-in), `base` skipped one of ten repetitions in 2 of 32 runs. WhisperKit sets the no-speech probability to zero, so `large-v3-turbo` can transcribe silence.

Gates: `testContinuousSpeechLosesNoChunk` (30 known sentences joined end to end, each must be covered, deterministic at temperature 0), `testSegmentStartsFollowSpeechAfterLeadingSilence`, and `FallbackSamplingTests` without a model.

### Models

`TranscriptionModel.catalog` lists the known models; any other folder in the store with what loading needs is usable too. Names reach the file system only after `isValidName` (letters, digits, `.`, `_`, `-`, no leading dot) and only inside the store.

| Catalog name | UI | Size | Languages |
|---|---|---|---|
| `openai_whisper-tiny` | Tiny | 79 MB | all |
| `openai_whisper-base` | Base | 149 MB | all |
| `openai_whisper-base.en` | Base (English) | 148 MB | English |
| `openai_whisper-small` (default) | Small | 489 MB | all |
| `openai_whisper-small.en` | Small (English) | 488 MB | English |
| `openai_whisper-large-v3-v20240930_turbo_632MB` | Large v3 Turbo | 648 MB | all |
| `openai_whisper-large-v3` | Large v3 | 3093 MB | all |

Builds come from `argmaxinc/whisperkit-coreml`. Its `openai_whisper-large-v3_turbo` is large-v3 with a full decoder (3.2 GB); the real turbo is the v20240930 build. A model is English-only when `config.json` says `vocab_size` 51,864.

- Storage: `TranscriptionModelSettings.folder`, default `~/Library/Application Support/Nokren/models/<name>/`: three `.mlmodelc` folders, `config.json`, `generation_config.json`, `tokenizer.json`, `tokenizer_config.json`. The CLI and the MCP server read the app's saved settings, so policy and folder hold everywhere. Changing the folder doesn't move models.
- Policy (`ModelDownloadPolicy`): Always Ask (default; Download button, `--download-model`, or MCP `allow_model_download`), Automatic (a job downloads a missing catalog model first), Offline Only. `TranscriptionModel.download` refuses under Offline before any request, so no caller can bypass it.
- Download: the Hub's tree API lists the model folder and tokenizer with sizes and hashes (`DownloadPlan`). Only the compiled models and JSON configs are planned; nothing fetched is executed. Too large (`maxBytes`) or not fitting with 256 MB to spare fails before any byte moves. Each file goes through its own Hub snapshot into a `TemporaryFolder` in the store, is checked against its listed size and hash (`FileDigest`), and the finished folder is installed with one rename. A cancelled download leaves nothing; a retry starts from zero.
- Limits: none in the app for catalog models (the button shows the size), 4 GB for other repositories, `--max-download-mb` in the CLI, the server's `--max-model-download-mb` for MCP (default 1024).
- The tokenizer is downloaded because WhisperKit would otherwise fetch it into `~/Documents/huggingface` on every load. With it and `download: false`, loading makes no network requests.
- ArgmaxCore's glob `name/*/*/*` misses `config.json`, so snapshots use `name/*` (the Hub's fnmatch lets `*` cross `/`).
- Other repositories (`TranscriptionModel.Source`) go through the same plan after every part is validated, then `validate`: no links, the three compiled models, a Whisper config, a local tokenizer and one real load. Local imports (`importModel`) use the same checks and limits. GGUF, PyTorch and safetensors have no backend.
- Automatic model: the best installed one for the language (Large v3 Turbo, Small, Small English, Large v3, Base, Base English, Tiny; English-only models only for English). With nothing installed it downloads Small under Automatic and otherwise fails.
- Deletion: the app disables Delete for a model a queued, running or pending chain step needs, the speaker model, or one being downloaded or imported, and the store folder can't change during transcription or downloads. The CLI deletes without these checks; a job that then finds the model gone fails with `modelMissing`.
- Without network the plan request fails and the error names huggingface.co.

### Speaker identification

Optional and off by default. SpeakerKit (same package) runs pyannote 3 on Core ML: segmenter, embedder, VBx PLDA. No Python, no network at inference.

- `SpeakerModel`: the folder `speakerkit-pyannote-v3` in the store (a name `isValidName` refuses), three folders of `argmaxinc/speakerkit-coreml` at a pinned commit, 11.25 MB. Same download policy, checks and single rename as transcription models.
- Runs in `WhisperKitStore`'s slot right after the transcription of the same file, so the two never compete for the Neural Engine.
- `SpeakerAlignment`: each word takes the speaker whose turns overlap it most, or the nearest turn within 1 s, else its neighbour's. A segment whose words change speaker is split there. No text is dropped (SpeakerKit's own `addSpeakerInfo` drops segments without words). Speakers are numbered by first appearance; overlapping speech goes to one speaker per word.
- An exact speaker count (1–20) or `auto`.
- Outputs: TXT `Name:` paragraphs, SRT `Name: ` prefixes, VTT `<v Name>`, JSON `speaker` per segment plus `speakers`. Names are one line, at most 60 characters, never saved with the options.
- No voiceprints: embeddings live only inside one SpeakerKit call.

### Languages

`TranscriptionLanguages` is built from WhisperKit's table (100 codes) and is what the app, `nokren languages` and `nokren_capabilities` show. `auto` is the default. Detection runs per VAD chunk; the transcript's language is the one with the most speech, and a `detectLanguage` pass over the first 30 s gives `languageConfidence`. An English-only model takes English only.

- Language switches inside one 30 s window aren't supported: Whisper keeps one language per window.
- Translate to English (multilingual models) and Vocabulary (Whisper prompt tokens) are advanced options.

### Availability

`WhisperKitEngine.unavailable` checks the environment before opening the source or loading a model.

- `needsAppleSilicon` on x86_64. WhisperKit 1.1.1 writes past its Float16 input buffers.
- `computeUnavailable` without IOSurface access, as in Codex `workspace-write`. Core ML can't run there and `AVAudioFile` can throw an uncatchable exception.

The CLI exits 2. `nokren models download` checks only the architecture. MCP reports `transcription_available` and rejects unsupported requests before queuing them. On Intel, the app explains the restriction, disables model downloads and hides presets that require transcription.

## Links

`LinkCleaner` is the one implementation, used by the menu bar, clipboard cleaning, Shortcuts, the CLI, the browser extension and MCP. Synchronous, pure, offline; rules (`LinkRules`) are Codable data.

- Text is never re-serialized: the link is split at the first `#` and `?`, and only raw query pieces whose decoded, lowercased name matches a rule are dropped. Everything kept stays byte for byte. The one path rewrite is Amazon's trailing `/ref=…`.
- A global tracking list (`utm_*`, `fbclid`, `gclid`, …, modelled on Firefox's query stripping and ClearURLs) plus site rules scoped by host and, where a name means something elsewhere, by path. Navigation parameters (`v`, `list`, `t`, `q`, …) are never listed; unknown parameters stay.
- Redirect wrappers (Google, Facebook, YouTube, VK, Slack, LinkedIn, Reddit, Bing, …) are unwrapped up to 4 levels when the destination is inside the URL. Shorteners need a request and aren't resolved.
- Left alone with a warning: links with user info, signed or credential parameters (`X-Amz-*`, `sig`, names ending in `token`, `code` with `state`, …) unless a rule names the parameter as tracking, and excepted hosts.
- Settings: exceptions and extra parameter names. The CLI doesn't read app settings and takes `--except` / `--strip`.

`InputClassifier.scan` reads links everywhere (sheets, menu bar, drops, CLI): http(s) with a dotted host, plus https added to `www.…` or `host.tld/…`. A bare `name.tld` stays a word, since `README.md` is a file name as often as a site; skipped words are named back. Links that differ only in tracking parameters, `www.` or host case count once.

### Clipboard

- The menu bar's clean button is SwiftUI's `PasteButton` while the field is empty: a user paste, so no pasteboard privacy alert.
- Automatic cleaning (off by default, `ClipboardWatcher`): there is no pasteboard-changed notification, so it polls `changeCount` once a second and calls `detectedPatterns(for: [\.probableWebURL])`, which neither reads nor alerts. It reads only under Always Allow, or once per launch under Ask so macOS can prompt. Never under Deny.
- `ClipboardLinkCleaner` touches only one plain-text item without rich representations, skips nspasteboard.org Concealed/Transient/AutoGenerated items, writes only when something was removed, re-checks `changeCount` before writing, and marks its own writes and Copy Original as handled.

## Documents

`DocumentConverter` (`JobSpec.convertDocument`) turns a PDF into Markdown with PDFKit and Vision: no dependencies, nothing downloaded. Docling, Marker and PyMuPDF4LLM need Python and large models, and Marker's GPL and PyMuPDF's AGPL rule out embedding; Docling stays a candidate for an optional external backend.

### Extraction (`PDFExtractor`)

1. Text layer: PDFKit `selectionsByLine`.
   - Runs of U+FFFD (dot leaders) collapse to a space. A page with more than one unmapped run per five letters, or private-use code points over a quarter of its letters, counts as having no text.
   - Presentation forms (`ﬁ`, Arabic contextual letters) become letters, so search finds the word.
   - `PageReader` reopens the document every 200 pages: `PDFDocument` keeps every parsed page until released.
2. Vision: pages without usable text are rendered at about 2,400 px and read by `RecognizeDocumentsRequest` in Balanced and Agent-Ready; Fast reads them only with `ocr` and otherwise reports them missing. Pages render one at a time (PDFKit isn't thread-safe), two recognitions run at once, and results apply in page order.
   - Text pages that look tabular also go to Vision: three or more rows split into the same 3+ column starts, or 2 starts with a short first cell, or a "Table N" / "Таблица N" caption. Bullets PDFKit returns as their own lines don't count.
   - Table cells are filled from the text layer under the cell, so they carry no OCR errors. A cell Vision cut short is widened to its neighbour only if Vision's own reading confirms the wider text. A table with a mostly empty column is discarded.
3. Structure:
   - Running headers and footers: small lines in the top or bottom 8% repeating (digits folded) on at least 10% of pages, and margin lines carrying the page number. Larger margin lines count only by exact text, so chapter headings survive. Sideways text in the outer 12% (arXiv stamps, watermarks) is dropped.
   - Headings, in order of trust: the bookmark outline when at least half its entries are found on their pages (a larger line under an outline heading nests one level below); section numbers that continue the document's sequence (2.1 after 2), with appendices starting their own; typography (dominant point size, title on the first two pages as level 1, body-size bold one level below the deepest size). Lines in figures, sideways lines and table-of-contents lines are never headings.
   - Two columns: a gutter in the middle 40% of the text area, tolerating a few crossing lines; each band is read left column first.
   - Paragraphs join wrapped lines; a line-end hyphen is kept (a compound can't be told from a hyphenation without a dictionary). No space between Chinese or Japanese characters. Numbered list items keep their numbers.
   - Link annotations become inline links when the anchor (≥ 4 characters) is a whole word on the page; the rest go to `index.json`.
   - Document text never becomes Markdown structure: `\`, `*`, backticks, edge `_`, `<tag` and leading `#`, `>`, `+`, `|`, `[`, `=`, `~`, `-`, `1.` are escaped. Text addressing an AI is content and stays verbatim.
   - The outline is read at most 32 levels deep and 20,000 nodes far: the walk recurses on a concurrency thread's small stack.
4. Warnings with page numbers: OCR pages, garbled text layers, pages skipped without OCR, pages with no text after OCR, detected tables, pages with math (kept as Unicode, no LaTeX).

### Figures (`PDFAssetExtractor`)

Agent-Ready saves figures in `assets/` and links them in reading order, for example `![Figure on page N](assets/page-012-figure-01.jpg)`. Fast and Balanced export text only. Nokren doesn't generate figure descriptions.

- `Sources/CGPDFShim` walks content streams in C: the macOS 26 SDK dropped the CGPDFScanner API from Swift. It tracks `q`/`Q`/`cm`, follows Form XObjects (Quartz wraps image draws in forms) and records painted paths and shadings as boxes.
- A DCT stream without masks, Decode array or ImageMask is copied byte for byte as `.jpg`. Everything else is rendered from the page at native resolution (≤ 4,096 px) as PNG, so masks and colour come from the renderer.
- One file per distinct stream hash. An image on more than 25% of pages keeps its first reference; only the repeats go.
- Strips and tiles that touch and overlap by less than half are rendered as one region.
- Skipped: images under 32×32 px, slivers (side < 16 px or aspect > 20:1), tiny placements, full-page placements (the scan or background), anything with two or more paragraph lines on top, and flat or near-white images (judged on a 128×128 reduction where a 1 px line still registers).
- Vector figures: painted-path boxes are clustered (grown 12 pt; thin lines bridge but can't qualify a cluster alone). A cluster covering 3–85% of the page with real 2D extent and no prose becomes a PNG region (≈1,400 px, at most 4 per page). Small boxed text is a code block or callout already in the Markdown. Pages where Vision read a table are excluded. Clustering stops after 50 million box comparisons.
- Encrypted PDFs get no figures and a warning: CGPDF has no unlock API.
- Per-page scan budgets: forms 16 deep, no re-entry into a form being scanned, 2,048 form calls (32 per form), 2,048 image draws, 100,000 paths, 256 MB of image bytes. Over budget, the page gets a warning.
- Assets are written to a `TemporaryFolder` as found, so memory stays bounded; names and bytes are deterministic.

Known limitations: tables of contents with leaders in separate columns become one paragraph per entry; body-size unnumbered headings are found only by bold, which PDFKit often loses; three or more columns read as two or one; formulas lose their layout; inline (BI/ID/EI) images aren't extracted; without an outline or numbering, heading levels depend on how often a size is used.

### Package, cache and output

- The package is `document.md` (`<!-- page N -->` before every page), `index.json`, `manifest.json` and `chunks/cNNNN.md`; formats in `skills/nokren/references/package-format.md`. Chunks split at the two top heading levels present and past 1,500 tokens.
- Output is byte-identical for the same bytes, options and `DocumentPackage.engineVersion`; bump it when output for the same input changes.
- Cache: `~/Library/Caches/Nokren/documents/<sha256(source hash | file name | options | engine version)>/`, built in `.staging-<uuid>` and renamed in one step. Limits `NokrenSettings.documentCache` (2 GB, 30 days unused; 0 turns a limit off); the CLI reads the app's limits.
  - Policy: damaged packages and expired ones go first, then the least recently used until under the size limit. Runs at launch, after every document job, when limits change and after `nokren doc convert`; `clear` removes everything not in use.
  - Leases: readers, copiers and builders hold a shared `flock` on `<key>.lock`, taken before checking the package exists and held until reading is done (the CLI holds them until exit). Cleanup locks exclusively without blocking and skips packages in use, so the app and the CLI never remove each other's packages. Eviction renames to `.trash-<uuid>` first and unlinks the lock while holding it; `lock` re-checks that the path still names the locked inode. `.cleanup.lock` serializes cleaners.
  - Only 64-hex package folders, their locks, `.staging-*` (older than an hour) and `.trash-*` are touched; symlinks are never followed. Originals and published output are outside the cache.
  - The cache holds plaintext. A cache hit for an encrypted PDF still needs the password, and a source that no longer opens fails closed. Passwords are never written to the cache, settings or history.
- Publishing: Fast and Balanced write `<name>.md`; Agent-Ready copies the package to `<name> Markdown/`. Both through `OutputFile`, never overwriting.
- Passwords aren't part of the job spec, because specs are saved in history. The CLI passes `--password` to the extractor. In the app the document sheet asks; `DocumentPasswords` keeps passwords in memory until the sheet closes and no document job is left. A job without the sheet (Finder, Shortcuts, menu bar) fails with a message to open the PDF in Nokren; Retry on a locked file reopens the sheet.
- Section ids map to a heading plus its occurrence, so repeated titles read the right section.
- The `doc` commands point fd 2 at /dev/null (PDFKit logs every `attributedString` call) and write their own messages to a saved copy of stderr; `NOKREN_DEBUG=1` keeps library output.
- `TokenEstimate`: characters per token by script (Latin 3.5, Cyrillic 2.4, other 1.5) plus 0.1 per word, calibrated against a GPT-2-family BPE tokenizer (`DocumentTokenTests`). Modern LLM tokenizers produce fewer tokens. Markdown costs about as much as plain text; the saving comes from reading only the sections a task needs.

## Media conversion

`MediaConverter` probes with ffprobe, encodes to a hidden temporary file in the destination and publishes with `OutputFile`.

- Audio extraction copies the source codec when the container accepts it, else re-encodes. Video copy is opt-in (`--copy`) and only when the codec fits and no height cap applies.
- Video uses VideoToolbox (`h264_videotoolbox`, `hevc_videotoolbox`) with hardware decoding; frames come back to system memory, so scaling and autorotation work, and undecodable streams fall back to software. A damaged frame can stop the VideoToolbox decoder for the rest of the file, so failures retry with software decoding. WebM is VP9 via libvpx with Opus audio. Bitrate comes from a bits-per-pixel table, never a fixed number.
- Progress: `-progress pipe:1`, one update per block, so fraction and rate stay together. A stretch without output growth says nothing about speed.
- Cancellation leaves no temporary file. ffmpeg failures keep the stderr tail for the inspector log.

## Images

`ImageConverter` uses ImageIO for everything except WebP, which it can read but not write; WebP goes through vendored libwebp with mux (`WebPEncoder`), so ICC and XMP survive. libwebp is compiled with `-O3` (`Vendored/libwebp`): at SwiftPM's Debug flags the encode is about 20× slower. `WebPEncoder` frees its RGBA copy before encoding, which matters because five images encode at once.

- Resizing and orientation baking use the thumbnail path with transform. Without a resize the EXIF orientation tag is kept, except for WebP, whose viewers ignore it.
- The source RGB colour space is kept and embedded (P3 stays P3); non-RGB sources become sRGB for WebP. Formats without alpha are composited onto white.
- `hasPixelData`: without IOSurface (agent sandboxes) the HEIC and AVIF decoders return a correctly sized image with no bytes, so every source except JPEG and PNG is checked before encoding and fails with `noPixelData` instead of writing a blank. JPEG and PNG decode in software and skip the second decode.
- A cut-off JPEG or PNG decodes without an error, so the container must reach its own end marker.
- Metadata `strip` (default) keeps only orientation and the ICC profile; `keep` copies EXIF/GPS/IPTC/TIFF, as XMP for WebP.
- Animated sources: only the first frame, and the outcome says so. WebP output over 16,383 px is rejected before decoding.
- Under the same sandboxes LaunchServices is unreachable and `InputClassifier` classifies nothing; the MCP tools say the type database is unreachable instead of "isn't an image".

## File safety

- Originals are never modified. Existing files are never replaced; collisions get Finder-style names (`photo 2.jpg`).
- Results start in a `TemporaryFolder` at the destination. `renamex_np(RENAME_EXCL)` publishes them. On exFAT, FAT and some SMB volumes, Nokren reserves the name with an empty placeholder and renames over it. A crash between those steps can leave the placeholder.
- `OutputFile.placeGroup` assigns one suffix to a video and its subtitles or to all formats of a transcript. If any name is taken, the whole group advances to the next number. On error, it rolls back files already placed.
- Across volumes, `FileCopy` copies to a `TemporaryFolder` at the destination. Cancellation or any read or write error stops the move. Nokren checks file counts and total bytes and publishes the copy before deleting the source.
- Every engine checks cancellation right before publishing.
- Download filename templates may not be absolute, start with `~`, or contain `..`.

### Temporary folders and crash recovery

Every unfinished output is inside `.nokren-<UUID>` in the folder the result goes to. A result leaves it with one rename, so removing the folder can't remove a result. Its record, `<UUID>.json` in `~/Library/Application Support/Nokren/temporary/`, holds the parent's resolved path, the volume UUID, and the folder's creation time and inode (none on exFAT and FAT). The record is written before the folder exists and completed before anything goes inside.

The owner holds an `flock` on the record while it works, and ffmpeg inherits it as stdin. A lock that can be taken proves the owner and its children are gone; a PID wouldn't, since PIDs are reused.

`TemporaryFolder.recover()` runs at app launch, when the app becomes active and at the start of each CLI command (at most a second). It reads only records and never searches. It removes a folder only if nobody holds the record and the folder matches the record's name, volume, creation time and inode, belongs to the user and is reached without a symlink. It deletes through directory descriptors, without following links or crossing volumes. Otherwise the folder stays and only the record goes. A record for a disconnected volume waits up to 180 days.

Not cleaned: leftovers of earlier versions (nothing proves whose they are), a folder whose parent moved after the crash, and a folder created while the registry couldn't be written (agent sandboxes) whose owner was killed.

`scripts/qa/crash-recovery.sh path/to/nokren` kills a real CLI mid-conversion, including on an exFAT image disconnected in between, and checks what is left.

## Support reminder

Nokren is free with every feature. The only prompt is one card at the foot of the sidebar (`SupportReminderCard`): no dialog, notification or menu bar entry.

- `SupportReminderPolicy`: 21 days after the first finished operation, 10 active days, 15 finished operations; at most once per 90 days, 180 after "Not now". "Never Show Again" ends it for good, and so does opening the support page. If macOS can't open the page, the card stays, shows the error, and nothing is recorded. Never while a job runs.
- Only successful downloads, conversions, transcriptions and documents count; link cleaning and MCP jobs don't. App surfaces count through `AppModel.queue` (each job id once); the CLI counts its own.
- `support.json` in Application Support, shared by the app and the CLI under `flock`. `NOKREN_SUPPORT_FILE` redirects it (tests do). Nothing leaves the Mac.
- The address is set once, as `NOKREN_SUPPORT_URL` in `project.yml`: https://github.com/sponsors/kiwrwby in Debug and Release. It reaches the app as `NokrenSupportURL` in Info.plist. `SupportDestination` accepts only HTTPS URLs with a host and no user name; anything else, or an empty value, removes the card and the settings section. See [distribution.md](distribution.md).
- `SupportButton`, in the card and in **Settings → General**, opens the page with `NSWorkspace`. The settings button stays after the reminder ends. Nokren doesn't ask GitHub anything and can't tell who sponsors it.

## Distribution

The app runs outside App Sandbox to launch external binaries and write to user-selected folders. See [build and signing](distribution.md) and [storage and network use](privacy.md).

## UI

Requires macOS 26 (system Liquid Glass components, no fallbacks).

- `NavigationSplitView`: a filter sidebar, a `Table` of transfers (sortable, multi-select, columns persisted), and an inspector with files, source, settings and log. `Transfer` flattens a live `Job` or a `HistoryEntry` into one row. Removing a row never deletes files.
- Pasting a link, opening files or dropping them on the app brings up the relevant sheet. Mixed drops open one sheet per file category in sequence. `SettingsStore` saves the choices as defaults.
- Progress labels have no `numericText` transition: the rolling digits filled CoreGraphics' glyph cache and kept the main thread busy.

### Results

- `ResultFile.inspect` checks an output: `available`, `moved`, `missing`, `volumeUnavailable(name)` or `noPermission`, and its `Kind` from the file itself (`%PDF-` bytes for yt-dlp's `.unknown_video`, an Agent-Ready folder by its `document.md` and `manifest.json`). A job stays Done when its files are gone; the status reads Missing.
- Checks run off the main thread at launch, after each job and on activation; an older check that finishes later is dropped. Actions re-check right before acting.
- `HistoryEntry.bookmarks` holds a bookmark for the first 4 outputs, resolved only when the path is missing, without UI or mounting. A bookmark into a Trash counts as deleted.
- Follow-up operations open the existing sheet with the output as input and write a new file next to it. `origin` links outputs to the job that made their input ("Made From", "Used For").
- `ResultMenu` is the one builder for the context menu, inspector, menu bar and File menu. Drags offer file contents, so Finder copies and never moves a result.

### Presets

An `OperationPreset` names a chain of compatible steps. A preset that fails to decode is skipped individually. `Job.followUps` holds the remaining steps. In `onFinish`, `JobQueue.continueChain` queues the next step for each compatible output and sets `origin`.

Each step writes a new file. Retry resumes at the failed or stopped step, even after relaunch. A crash between recording a finished step and saving the next can still break the chain.

### Layout

The minimum window is 640 × 440 pt. The table always shows Name, Progress and Status. It adds Size and Speed at roughly 590 pt of table width and the remaining columns at 800 pt. `ColumnRefit` fits columns that appear one layout pass after a resize. Columns that don't fit are hidden through `TableColumnCustomization` once the width settles. The saved customization keeps the person's own choice.

Below 720 pt of detail width the inspector opens as a sheet. The decision uses window and sidebar state to avoid a layout loop. Toolbar labels collapse to icons and `ViewThatFits` trims the status bar. Settings opens from the bottom of the sidebar.

Settings is a `NavigationSplitView` with one `SettingsPane` per topic. All five output folders are in General. Tools and the command-line setup share the last pane. The window has one size, so switching panes moves nothing.

SwiftUI doesn't animate a sheet's height and the sheet is centered in its window, so a choice must not change that height. Controls that don't apply are disabled, and `MediaSheet` has one height for its three modes.

### Menu bar

`StatusItemController` owns an `NSStatusItem` and an `NSPopover`, because `MenuBarExtra` can't take files dropped on its icon. Drops reach the button's window through the controller; files and links go to `MenuBarTray`. The popover's content exists only while it is open, so an idle Nokren runs no view updates, and the icon follows `activeJobCount` through Observation. Jobs started there and from services are background jobs and post grouped banners (`Notifier`).

### Single instance

A second process with the same bundle identifier (`open -n`, another copy) never calls `AppModel.start()`, so it doesn't clean the running instance's staging or watch the clipboard, and shows no Dock icon or window. It hands its files to the running instance with `NSWorkspace.open(_:withApplicationAt:)` and quits; if a hand-over fails it lists the paths in an alert and exits 1, so files are never dropped silently.

### Finder, Share menu and Shortcuts

Finder lists four `NSServices` under **Services**. An empty `NSRequiredContext` keeps macOS from disabling them by default. `pbs` delivers requests to the running app, sharing its queue, settings and history. `AppModel.startQuickJobs` uses saved settings. **Transcribe with Nokren** never downloads a model implicitly.

macOS activates Nokren for each service. After an immediate action, `ServiceProvider` returns focus to the caller or hides Nokren if the service launched it. `CFBundleDocumentTypes` with rank `Alternate` adds Nokren to **Open With** without making it the default.

Shortcuts actions (`FileIntents`) take files on disk, wait for their jobs and return the outputs. **Apply Preset** supports **Use as Quick Action** in Finder. On macOS 27.3, `linkd` rejects App Intents clients without a Team ID, so these actions can't run in the ad hoc build.

Share extension (`NokrenShare.appex`, `app.nokren.Nokren.Share`): images, audio, video, PDFs, folders and web links, no options. macOS loads share extensions only sandboxed, and its entitlements are `app-sandbox` and `files.user-selected.read-only` only (`verify.sh` checks). Without a Team ID there is no app group, so LaunchServices is the only channel, and it refuses documents the app doesn't claim and files the caller can't read:

- Files on disk go by path. HEIC doesn't: with Format set to Automatic, ShareKit in the host app converts it to PNG in a temporary folder and offers only that copy.
- Web links go in `.nokrenlinks` files (JSON, at most 100 links of 8,192 bytes, 1 MB), a type the app owns. A `.webloc` written in a sandbox is quarantined and makes Gatekeeper ask on every open.
- Content that isn't a file yet, and files under `~/Library/Containers`, `~/Library/Group Containers` or `/var/folders`, are copied into the extension's temporary folder as `<UUID>/<name>` (`SharedStaging`). `SharedItems.adopt` in the app moves them to the download folder (results are written next to their source, and the container is cleared) and deletes the link files. Copies carry `com.apple.quarantine`.

Neither side trusts the other:

- `adopt` takes only `<UUID>/<name>`, a regular file or folder inside a real folder. Through a symlink a compromised extension could have any of the person's files moved.
- A link file is used whole or not at all: within the limits, every entry one http(s) link. Any app can open a `.nokrenlinks` file in Nokren, so this holds for files from anywhere.
- Suggested names become one visible file name of at most 200 bytes plus extension. Archived images decode with secure coding, up to 256 MB and 150 megapixels.
- Both sides hold a shared `flock` on the item folders they use; the extension's sweep removes only day-old UUID folders nobody holds.

Share starts disabled. **Settings → General → Share Menu** opens the system Extensions pane.

### Conventions

- Accent: `Color.accentColor` or inherited tint only; the `AccentColor` asset applies only under Multicolor.
- Liquid Glass from standard components; custom glass only on the floating status bar and the drop overlay. The status bar uses `safeAreaInset`: `safeAreaBar`'s scroll edge effect draws broken bands over `NSTableView`.
- Status is never colour-only: symbol plus word, colour on the symbol.
- System font; numbers `.monospacedDigit()`. Motion is critically damped; Reduce Motion turns transitions into cross-fades.
- Files from Finder arrive through `AppDelegate.application(_:open:)`; SwiftUI's `onOpenURL` delivers only the first of several.
