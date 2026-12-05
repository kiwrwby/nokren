# Architecture

## Targets

| Target | What it is |
|---|---|
| `NokrenCore` (SwiftPM library) | Operations, backends, job queue, settings, history. No UI. |
| `nokren` (SwiftPM executable) | CLI over `JobEngine`; `nokren mcp serve` runs the MCP server. |
| `NokrenMCP` (SwiftPM library) | MCP server: stdio JSON-RPC, tools over `JobQueue`, access policy. See mcp.md. |
| `Nokren` (Xcode app, generated from `project.yml` by XcodeGen) | SwiftUI shell over `NokrenCore`. |
| `NokrenBridge` (SwiftPM library) | Browser extension protocol, URL policy, Unix socket server, host manifests. Foundation and Security only. See browser-extension.md. |
| `nokren-browser-host` (SwiftPM executable; XcodeGen tool `NokrenBrowserHost`, embedded in `Contents/Helpers`) | Native messaging host: relays browser ⇄ app socket. |

`Nokren.xcodeproj` is generated and git-ignored: run `xcodegen generate` after adding or removing app files.

## Operation flow

`JobSpec` (Codable enum: `.download`, `.convertImage`, `.convertMedia`, `.transcribe`, `.convertDocument`, `.fetchDocument`, `.convertArticle`) is the one description of an operation. Every surface builds a `JobSpec` and hands it to `JobEngine.run`, either directly (CLI) or through `JobQueue` (app).

`JobQueue` is the single owner of job state (`@MainActor @Observable`). Rules:

- Two lanes, `network` and `local`, with separate concurrency limits (3 network jobs; half the cores, at least 2, for local ones), so a slow download never blocks a conversion.
- A `JobResource` is held by one job at a time: `videoEncode` (video conversions) and `transcription`. A job waiting for its resource stays queued and lets later jobs of other kinds start. Before, waiting jobs held lane slots: three VideoToolbox encodes ran side by side for no speed-up (40 s together, as one after another) and transcriptions queued inside `WhisperKitStore`, so in a batch of 3 videos, 5 transcriptions, 6 images and 2 scanned PDFs the images finished at 17–25 s and the PDFs at 18–51 s. Now the images finish at 1.3 s, the PDFs at 4 s and the first video at 13.5 s; the batch still takes 40 s, the encoder's time.
- Each start increments `Job.attempt`. Progress and results carry the attempt; anything from an older attempt (cancelled, then retried) is dropped.
- Progress flows through an `AsyncStream` with a newest-only buffer, so the UI sees ordered, coalesced updates.
- Cancel marks the job cancelled immediately and frees its slot; the task moves to `draining` until its processes have exited. `shutdown()` (called from `applicationShouldTerminate` after a confirmation) cancels everything and awaits the drained tasks, so no yt-dlp outlives the app.

Queue state is runtime-only. `HistoryStore` persists finished jobs (≤ 300) to `~/Library/Application Support/Nokren/history.json`; `SettingsStore` persists `NokrenSettings` as JSON in `UserDefaults` (`settings.v1`).

## External tools

`Toolchain.discover()` runs before every job and resolves `yt-dlp`, `ffmpeg` and a JS runtime from `~/Library/Application Support/Nokren/bin`, then Homebrew paths, then `PATH`. It is never persisted. The managed directory comes first so updates installed by Nokren win over a stale Homebrew copy.

`ProcessRunner` always takes an argument array (no shell), closes stdin, and streams stdout/stderr line by line through `readabilityHandler`. `FileHandle.bytes` is not used: it serializes blocking reads across handles, so one quiet process stalled the output of every other job.

Cancellation sends SIGINT to the child; after 5 s it SIGKILLs the child and all its descendants (`proc_listchildpids`). The tree kill matters because `yt-dlp_macos` is a PyInstaller bootloader with a Python child (and that child's ffmpeg): killing only the bootloader orphans them and keeps our pipes open.

The CLI turns its own SIGINT and SIGTERM into task cancellation (`TerminationSignals`). Killed with the default handler, it left its ffmpeg running and a hidden `.nokren-*` temp file in the destination, because children are not in a process group we signal; agents kill commands on timeout, so this matters.

yt-dlp is called with `--ignore-config --no-plugin-dirs`, with its staging folder as working directory, and with `--` before the URL.

## Downloads

yt-dlp never writes into the user's folder. It downloads into `~/Library/Caches/Nokren/downloads/<sha256 of the request>/`; after a successful run `Downloader.publish` moves every finished file (including subtitles and template subfolders, excluding `.part`) into the destination with `OutputFile.place`.

Reason: given the real destination, yt-dlp treats a same-named existing file as "already downloaded", post-processes it and deletes it (observed: an audio-only run destroyed an existing video).

The staging folder is named by a hash of the request, so a retry after a failure resumes `.part` files. Exclusive use is held with `flock` on `<name>.lock` (`StagingLease`); a second run of the same request, in this process or in the CLI, gets a private `<name>-<random>` folder instead of sharing files. The folder is removed on success, on cancel, and on failure when empty; folders untouched for 7 days are swept at app launch.

A playlist where some items fail makes yt-dlp exit non-zero. If any item finished, the finished files are published and the job succeeds with a "Some items failed" note; otherwise it fails.

Mapping yt-dlp's reported paths to published files goes through relative subpaths (`subpathsOfDirectory`) and a prefix match against the spellings of the staging root (`/var` vs `/private/var`, on-disk case).

Format defaults: Prefer MP4 (`preferCompatible`) is on, so `--format-sort vcodec:h264,acodec:aac` plus `--merge-output-format mp4` pick streams QuickTime plays without re-encoding. A Quality cap goes first in the sort (`res:N,…`), so "Up to 2160p" on YouTube takes 4K VP9 over 1080p H.264. `before_dl` prints `%(vcodec)s`, and when no H.264 or HEVC arrived `YTDLP.compatibilityNote` adds a note naming the codec. Whole Playlist (`allowPlaylist`) is off by default and is a per-download choice in the sheet: settings never restore it.

Overall progress: `before_dl` prints `format_id`; the number of `+`-separated parts is the number of streams, and `DownloadProgressTracker` folds stream and playlist position into one fraction.

## Transcription

`Transcriber` (`JobSpec.transcribe`, local lane) turns speech into text files on-device. The backend boundary is the `TranscriptionEngine` protocol; `WhisperKitEngine` (WhisperKit from `argmax-oss-swift`, Core ML) is the only implementation.

- Input gate: ffmpeg/ffprobe are required. ffprobe must read the file and find an audio stream, otherwise the job fails with `MediaConversionError.unreadable` / `.noAudioStream` before the model loads. Video sources, and audio in containers `AVAudioFile` can't open (audio-only WebM failed with a generic engine error before), get their audio extracted by `MediaConverter` into a scratch folder under the temp directory (removed on every exit path); other audio files go to WhisperKit directly. The source file is only read.
- `WhisperKitStore` (actor) runs one transcription at a time and keeps one model loaded. Jobs queue on a slot; a queued job reports phase "Waiting" and a cancelled one leaves the queue immediately without ever holding the slot. Switching models unloads the previous one first; after 120 s without work the model is unloaded (`idleUnloadTask`, cancelled by the next acquire).
- Decoding uses `chunkingStrategy: .vad` with 4 workers. Sequential long-form decoding silently dropped whole 30 s windows of speech (77 s in one 22-minute episode); VAD chunking keeps them. 4 workers instead of WhisperKit's macOS default 16: about 20% slower, about 130 MB less peak memory with `small`.
- `firstTokenLogProbThreshold` is turned off (`nil`). It is a WhisperKit addition, not part of OpenAI Whisper: a VAD chunk that starts mid-sentence has an unlikely first token, the temperature fallback climbs to 1.0, samples `<|endoftext|>` and the whole chunk (up to 30 s) comes back as one empty segment. Measured before the change: 51 s of speech missing in a 14-minute lecture, 126 s in a 22-minute episode, and half of a 101 s synthesized monologue with `small`. The no-speech, log-prob and compression-ratio fallbacks stay at WhisperKit's defaults. Fewer fallbacks also halved CPU time on the lecture. `testContinuousSpeechLosesNoChunk` guards it.
- Word timestamps are always on. WhisperKit 1.1.1 prefills every decoding window with `<|0.00|>` (its `TimestampRulesFilter` keeps the initial-timestamp rule commented out as a TODO), so a window that opens on silence gets timestamp tokens anchored at its start. From the tokens alone pyannote's 30 s sample, speech from 6.7 s, came out as whole-second cues from 0 s with tiny, base and small (base: 0–1 s, 1–2 s, 2–3 s), and large-v3-turbo stretched its first cue over the silence (0.00–6.88 s); on AMI ES2004a (17.5 min) 18–44 of 240–280 segment starts sat on whole seconds. Word alignment (DTW over the decoder's cross-attention, which the decoder model computes on every step anyway) re-derives segment bounds: the sample's first cue starts at 6.70–6.80 s against an energy onset of 6.77 s, later cues within 0.35 s, and AMI keeps 5–8 whole-second starts, about what a 0.02 s grid gives by chance. `testSegmentStartsFollowSpeechAfterLeadingSilence` guards it with a two-voice `say` dialog after 6.7 s of silence. Cost, measured 2026-12-06 (Apple M5, 16 GB, release CLI, `--language en`, warm Core ML cache, two runs each; wall time including model load, peak memory footprint): on the 30 s sample no difference above run noise (tiny 0.7 s, base 0.8–1.0 s, small 6.2–7.2 s, large-v3-turbo 2.8–3.5 s; 100–150 MB); on AMI tiny 5.6–5.7 → 6.0–6.4 s, base 9.3–9.6 → 9.6–10.6 s, small 31.6–32.4 → 32.9–33.4 s, large-v3-turbo 43.3–43.6 → 42.5–43.2 s, peak memory unchanged within run-to-run spread (tiny ~440 MB, base 425 → 445 MB, small and large-v3-turbo 490–540 MB either way). `small` drops the first ~14 s of the sample in some runs with and without word timestamps (temperature fallback samples); without them the loss was hidden behind a cue at 0.00. The same hiding applied to a known chunk loss: on `testContinuousSpeechLosesNoChunk`'s 101 s monologue `base` drops the first VAD chunk (about 25 s) in 6 of 8 runs with word timestamps and 7 of 8 without. The temperature fallback samples `<|0.08|> и <|24.6|>`, which passes the log-prob (−0.25) and compression (0.67) checks, and the seek jumps past the chunk. From the tokens that one word spanned 0–24.6 s and the test counted it as covered; with word bounds it fails on it. Not fixed yet.
- Progress is WhisperKit's own `Progress` (finished VAD chunks plus seek position inside running ones), read on each segment callback, capped at 0.95 and kept monotonic. It typically ends around 85% and then jumps to done, because the last chunks finish without a new segment callback.
- Cancellation: the decode callback returns `false`, which stops WhisperKit's loop; `Task.checkCancellation()` runs again before and during export. Exports are all-or-nothing: if any format fails or the job is cancelled, already committed outputs of that job are removed.
- Text cleanup: `skipSpecialTokens`, plus `WhisperKitStore.visibleText` strips any remaining `<|…|>` tokens and drops `[BLANK_AUDIO]` segments and segments that consist only of subtitle credits ("Редактор субтитров А.Семкин", "Корректор А.Егорова"), which Russian Whisper emits over music and sound effects (17 such lines in one 22-minute episode). Speech that mentions those words is kept. No speech at all is `TranscriptionError.noSpeech`. Other bracketed markers such as `[музыка]` are kept.
- Exports: TXT (paragraph per segment), SRT (sequential cue numbers), VTT (`&`, `<`, `>` escaped) and JSON (`language`, `model`, timed segments). Blank lines inside a segment are collapsed so they can't end a cue. Files are written with the temp-file + exclusive-rename flow (`OutputFile.commit`), so an existing name gets " 2".

### Models

`TranscriptionModel.catalog` lists the models Nokren knows by name and size; any other folder in the model store that has what loading needs (`installed(store:)`) is usable too. A name reaches the file system only after `isValidName` (letters, digits, `.`, `_`, `-`, no leading dot) and only inside the store. Catalog builds come from `argmaxinc/whisperkit-coreml`; sizes include the tokenizer (checked 2026-11-30):

| Catalog name | UI | Size | Languages |
|---|---|---|---|
| `openai_whisper-tiny` | Tiny | 79 MB | all |
| `openai_whisper-base` | Base | 149 MB | all |
| `openai_whisper-base.en` | Base (English) | 148 MB | English |
| `openai_whisper-small` (default) | Small | 489 MB | all |
| `openai_whisper-small.en` | Small (English) | 488 MB | English |
| `openai_whisper-large-v3-v20240930_turbo_632MB` | Large v3 Turbo | 648 MB | all |
| `openai_whisper-large-v3` | Large v3 | 3093 MB | all |

`openai_whisper-large-v3_turbo` in that repo is large-v3 with a full 32-layer decoder (3.2 GB), not OpenAI's large-v3-turbo; the real turbo is the v20240930 build. A model is English-only when its `config.json` says `vocab_size` 51,864 (multilingual Whisper vocabularies have 51,865 or 51,866).

- Storage: `TranscriptionModelSettings.folder`, default `~/Library/Application Support/Nokren/models/<name>/`, containing the three `.mlmodelc` folders, `config.json`, `generation_config.json`, and `tokenizer.json` + `tokenizer_config.json`. `isDownloaded` requires all of them. The settings live in the app's `NokrenSettings.transcriptionModels`; the CLI and the MCP server read the app's saved copy (`TranscriptionModelSettings.current`), so policy and folder hold everywhere. Changing the folder doesn't move models.
- Download policy (`ModelDownloadPolicy`): Always Ask (default: Download button, `--download-model`, or an MCP call with `allow_model_download`), Automatic (a job that needs a missing catalog model downloads it first, from any surface), Offline Only. `TranscriptionModel.download` refuses under Offline before any request, so no caller can bypass it; the MCP tool also refuses before starting a job, whatever the agent passes.
- `TranscriptionModel.download` first asks the Hub's tree API for the model folder and the tokenizer files with their sizes (`DownloadPlan`). Only the three `.mlmodelc` folders and the JSON configs are planned; nothing else in a repository is fetched, and nothing fetched is ever executed. A plan over `maxBytes` fails with `modelTooLarge`; one that doesn't fit on the store's volume with 256 MB to spare (`volumeAvailableCapacityForImportantUsage`) fails with `notEnoughSpace`. Both happen before any model byte moves. Limits: none in the app (the button shows the size), `--max-download-mb` in the CLI, and for MCP the server's `--max-model-download-mb` (default 1024 MB, set by whoever launches the server).
- Other repositories (`TranscriptionModel.Source`: owner/name, folder, revision, optional tokenizer repository) go through the same plan after validation of every part (no `..`, no slashes in a revision, folder names that are valid model names), and through `validate` before installation: no links, the three compiled models, a Whisper `config.json`, a local tokenizer, and one real `WhisperKit` load with the installed WhisperKit version. Settings → Transcription → Add from Hugging Face and `nokren models download --repo … --folder … [--revision …]` use it. `importModel` copies a local folder (only the files above) through the same validation. GGUF, PyTorch and safetensors models aren't supported: there's no backend for them. Checked 2026-11-30: `openai_whisper-tiny.en` via `--repo` with `--tokenizer openai/whisper-tiny.en` downloaded (79 MB, 30 s), validated, loaded and transcribed English; a folder of GGUF weights, a folder with a link to `/etc/hosts` and a folder with fake weights were refused.
- Automatic model (`TranscriptionOptions.model == "auto"`): the best installed model for the language, in the order Large v3 Turbo, Small, Small (English), Large v3, Base, Base (English), Tiny, English-only models only for English; with nothing installed it downloads Small under the Automatic policy and otherwise fails with "No transcription model is installed".
- Deletion: Settings → Transcription (with a confirmation, disabled while a transcription runs) and `nokren models delete NAME`. A loaded model stays in memory until `WhisperKitStore` unloads it (120 s idle).
- Files are fetched one Hub snapshot per file into a system `.itemReplacementDirectory` staging folder on the same volume, so each snapshot's progress is that file's bytes and the sum is byte-accurate. The Hub reports every 10 MB chunk; progress goes out in whole-percent steps. Each file is checked against its listed size. The finished folder is installed with one rename (`replaceItemAt` if the target already exists, for example when the app and the CLI download the same model at once). An interrupted or cancelled download leaves no partial model; Hub's own `checkCancellation` per file and the transfer cancel stop it within seconds. Partial files live in the staging folder, so a retry starts from zero, and a download interrupted by quitting leaves that folder for the system to clear. `store:` is injectable; the network tests (`NetworkTests`, opt-in) download into a temporary store and never touch the user's.
- Without network (an agent sandbox, offline), the plan request fails and the error names huggingface.co and says to download outside the sandbox. Hub's own offline mode is never reached: it would report "Repository not available locally".
- Visibility: Settings → Transcription lists catalog and other installed models with their state, Download/Delete, the space used, the folder and the policy; `nokren models [--json]` prints the same with the policy; `nokren_capabilities` lists them for agents with `model_download_limit_mb`, `transcription_download_policy` and `transcription_languages`.

### Speaker identification

Optional, off by default (`TranscriptionOptions.identifiesSpeakers`, `speakerCount`, `speakerNames`; old saved options decode with it off). SpeakerKit from the same argmax-oss-swift package runs pyannote 3 (segmenter, embedder, VBx PLDA clustering) on Core ML; no Python and no network at inference.

- Model: `SpeakerModel`, the folder `speakerkit-pyannote-v3` in the model store, a name `TranscriptionModel.isValidName` refuses so no transcription model can take or delete it. It is three part folders of `argmaxinc/speakerkit-coreml` at a pinned commit (the W8A16 segmenter and embedder, the W32A32 PLDA: 11.25 MB). `SpeakerModel.download` uses the same plan, size and space checks, per-file size and hash checks (`FileDigest`), staging folder and single rename as `TranscriptionModel.download`, and the same policy: Offline Only refuses before any request; Always Ask needs the Download button, `--download-model`, `nokren models download speakers` or `allow_model_download`; Automatic fetches it when a job needs it. `PyannoteConfig(download: false)` loads only from that folder.
- Scheduling: diarization runs in `WhisperKitStore`'s single slot right after the transcription of the same file, so the two models never compete for the Neural Engine, and both unload after 120 s idle. Cancellation is checked between the phases and inside SpeakerKit. Phase "Identifying Speakers" reports SpeakerKit's progress.
- Alignment (`SpeakerAlignment`): every word has its own time (word timestamps are always on, see Transcription). Each word takes the speaker whose turns overlap it most, or the nearest turn within 1 s; a word without either keeps its neighbour's. A segment whose words change speaker is split at that word; a segment without word timings takes the speaker it overlaps most. No text is dropped (SpeakerKit's own `addSpeakerInfo` drops segments without words). Speakers are numbered by first appearance. Overlapping speech is attributed to one speaker per word.
- `PyannoteDiarizationOptions` takes an exact speaker count only (1–20 here); `auto` lets clustering decide.
- Outputs: TXT merges consecutive paragraphs of one speaker under `Name:`; SRT prefixes `Name: `; VTT uses `<v Name>` with the name escaped; JSON adds `speaker` per segment and a top-level `speakers` list of `{id, name}`. Names are one line, at most 60 characters. Without speakers no format carries speaker markup. `JobOutcome.speakers` and `HistoryEntry.speakers` carry the count to the inspector, `--json` and MCP.
- No voiceprints: embeddings exist only inside SpeakerKit for one call. Nothing is stored or compared across recordings.
- Measured 2026-12-06 (Apple M5, 16 GB, `base`, release CLI, transcript-level DER with a 0.25 s collar, overlap scored): AMI ES2004a, a 17.5-minute four-person meeting: without speakers 15.2 s and 0.48 GB peak; `auto` 16.3 s, 1.08 GB, 5 speakers found, DER 27.9% (miss 24.3%, false alarm 2.8%, confusion 0.8%); count 4: 11.7 s, 0.93 GB, DER 27.8%. Miss is speech with no transcript words, overlap included; of the attributed words 98.7% went to the right speaker. pyannote's 30-second two-speaker sample: DER 9.9% (with added noise 9.1%); with 20 s of inserted silence `auto` merged the two voices (DER 54.7%, 28.8% with the count given). Synthetic `say` voices (not representative): single speaker 5.1%, silence 4.3%, noise 20.2%, four languages 22.9%, a 3-voice dialog 28–30%. Model download 60 s for 25 files.

### Languages

`TranscriptionLanguages` is the one table, built from WhisperKit's `Constants.languages` (100 codes); the app's searchable picker (names in the user's language, English names and codes), `nokren languages` and `nokren_capabilities` all show it, and the CLI and MCP accept a code or an English name. `auto` (Detect) is the default. An English-only model offers English only; a request for another language fails with `languageUnsupported`, and Detect with such a model adds a note that other languages come out as made-up English.

- Detection: decoding detects per VAD chunk (≤ 30 s); the transcript's language is the one with the most speech time. A separate `detectLanguage` pass over the first 30 s gives Whisper's probability for its pick (the language tokens' softmax), reported as `languageConfidence` only when the language was detected. It costs one encoder pass. Each segment carries its chunk's language in the JSON export.
- Results: `JobOutcome.language`/`languageConfidence`, kept in history, shown in the inspector, in `nokren transcribe --json` and in the MCP job status (`language`, `language_confidence`).
- Measured 2026-11-30 (macOS voices, `small` / `base`): English 0.998 / 0.998, Russian 0.989 / 0.994, Kazakh 0.865 / 0.775, Turkish 0.994 / 0.996. Uzbek: not tested, macOS has no Uzbek voice and no Uzbek recording was available. Silence: "no speech". A 0.7 s "Hello." came back as no speech: WhisperKit's chunker yields no chunk under its 1 s padding, so clips under 2 s are padded with silence, and now read "Hello.".
- Recordings that switch language inside one 30 s window aren't supported: Whisper keeps one language per window. English–Russian–English (17 s): `base` translated the Russian sentence into English; `small` gave 12 to 49 of the 44 words across ten identical runs (temperature-fallback sampling; the old build did the same). A per-segment re-detection pass was tried and dropped: with `small` it took the whole clip as one Russian segment and lost the English text.
- Advanced options (a collapsed section in the sheet, flags in the CLI and MCP): Translate to English (Whisper's translate task, multilingual models only) and Vocabulary (encoded as Whisper's prompt tokens with prefill).

- The tokenizer is part of the download because WhisperKit otherwise fetches it from the Hub on every model load into `~/Documents/huggingface`. With the local tokenizer and `download: false`, loading a model makes no network requests: a transcription under `sandbox-exec` with `(deny network*)` succeeds (checked 2026-11-23).
- Agent sandboxes: without IOSurface access (Codex `workspace-write`) Core ML can't run, and WhisperKit's `AVAudioFile` reader raises an Objective-C exception (`'fmt?'` from `setFramePosition`) on AAC, which Swift can't catch: the process died with SIGABRT. `TranscriptionEngine.checkAvailability` runs before the source is probed; `WhisperKitEngine` checks `SandboxProbe.canCreateIOSurface` and throws `computeUnavailable`. The CLI checks it before any model handling, the MCP tool before starting a job, and `nokren_capabilities` reports `transcription_available`.
- ArgmaxCore's `ModelDownloader` glob (`name/*/*/*`) misses `config.json` at depth 1, so the download calls `HubApiWrapper.snapshot` with `name/*` (the Hub's fnmatch lets `*` cross `/`).

## Links

`LinkCleaner` (NokrenCore) is the one link-cleaning implementation; the menu bar, clipboard cleaning, the `CleanLinkIntent` Shortcuts action and `nokren link clean` all call it. It is synchronous, pure and offline, and its rules (`LinkRules`) are Codable data. The browser extension and the MCP tool go through the same cleaner.

- Text is never re-serialized. A link is split at the first `#` (the fragment is kept verbatim) and the first `?`; only raw query pieces between `&` are dropped, matched by their percent-decoded, lowercased name. Kept pieces, their order, duplicates, `+`/`%20` and Unicode stay byte for byte. The one path rewrite is Amazon's trailing `/ref=…` segment.
- Rules: a global tracking list (`utm_*`, `fbclid`, `gclid`, `msclkid`, `yclid`, HubSpot/Mailchimp/Marketo ids, …, modelled on Firefox's query-stripping list and ClearURLs) plus site rules scoped by host and, where a name is functional elsewhere, by path (Google Search only on `/search`, so Docs keep their parameters). Navigation parameters (YouTube `v`, `list`, `index`, `t`; search `q`; Amazon `th`, `psc`) are never listed. Unknown parameters are kept.
- Redirect wrappers are unwrapped only when the destination is inside the URL: Google `/url`, Google AMP `/amp/s/`, Facebook/Instagram `l.php`, YouTube `/redirect`, VK `away.php`, Steam, Slack, DuckDuckGo, LinkedIn, Reddit `out.`, Bing `/ck/a` (base64). At most 4 levels; a destination that isn't an http(s) link leaves the wrapper as is. Shorteners (`t.co`, `bit.ly`) need a network request and are not resolved.
- Skipped, returned unchanged with a warning: links with user info, links carrying a signature or credential parameter (`sig`, `signature`, `X-Amz-*`, `X-Goog-*`, `Key-Pair-Id`, names ending in `token`/`signature`/`secret`/`password`, `key`, `code`+`state`, …) unless a rule names that parameter as tracking, and excepted hosts. Signed URLs cover the whole query, so removing even `utm_source` breaks them.
- User settings (`LinkSettings`): exceptions (normalized from what people type: scheme, `www.`, `*.`, port and path are dropped) and extra parameter names (`campaign_*`; a bare `*` is ignored). The CLI doesn't read app settings and takes `--except` / `--strip` instead.

### Clipboard

- Menu bar: with the quick-add field empty, the clean slot is SwiftUI's `PasteButton`; macOS treats it as a user paste, so it never triggers the pasteboard privacy alert. With text in the field, the button cleans that text. Either way the result is copied and shown in `LinkCleaningCard` (Copy, Copy Original, Download).
- Automatic cleaning (`LinkSettings.cleansClipboard`, off by default) runs in `ClipboardWatcher`. macOS 15.4+ alerts on programmatic reads of the general pasteboard (`NSPasteboard.accessBehavior`, System Settings → Privacy & Security → Paste from Other Apps), and there is no pasteboard-changed notification. So the watcher polls `changeCount` once a second (≈1 µs per read; nothing runs while the feature is off). On a change it calls `detectedPatterns(for: [\.probableWebURL])`, which neither reads nor alerts. It reads the item only under Always Allow, or once per launch under Ask so that macOS can prompt and list Nokren. It never reads under Deny.
- `ClipboardLinkCleaner` makes the decision and is tested with a fake pasteboard:
  - It handles exactly one item with plain text and no rich representation (HTML, RTF, files, images). It skips nspasteboard.org Concealed/Transient/AutoGenerated items, which password managers set.
  - It writes only when the cleaner removed something, and re-checks `changeCount` before writing so it never overwrites a newer copy.
  - It records its own write's change count, so its own write is not processed again. The app's own copies (Copy Original) are marked as handled.
  - The replacement carries `org.nspasteboard.source` for clipboard managers.

## Documents

`DocumentConverter` (`JobSpec.convertDocument`, local lane) turns a PDF into Markdown on-device; `nokren doc` and the app use it. Decision and alternatives: research.md, PDF to Markdown.

### Extraction (`PDFExtractor`)

1. **Text layer.** PDFKit `selectionsByLine` gives line text and bounds per page.
   - Runs of U+FFFD (dot leaders drawn with unmapped glyphs) collapse to a space.
   - A page counts as garbled and is treated as having no text when unmapped runs exceed one per five letters, or private-use code points exceed a quarter of its letters.
   - `PDFDocument` keeps every page it parsed until released. `PageReader` reopens the document every 200 pages: 1.6 GB → 110 MB on a 4,351-page manual, at the same speed.
2. **Vision.** Pages without usable text are rendered at about 2,400 px on the long side and read by `RecognizeDocumentsRequest` (ru + en, automatic language) in Balanced and Agent-Ready. Fast reads them only with `ocr`, and otherwise reports each one as missing. Pages render one at a time (PDFKit isn't thread-safe) and two recognitions run at once; results are applied in page order, so output doesn't depend on timing. On a 20-page scan that is 3.5 → 2.1 s for 186 → 252 MB peak footprint; three at once gave 1.6 s and 306 MB, too much with several documents converting.
   - Text pages that look tabular also go to Vision. That means at least three rows (lines that overlap vertically by half, so an icon centred on a two-line label shares its row) split into the same 3+ column starts, or into 2 starts with a short first cell (a key and its description). Two-column prose, tables of contents (title + page number) and lists whose bullets PDFKit returns as lines of their own don't count; counting bullets sent 139 of the 266 pages of Apple Platform Security to Vision (28 s and a 2 GB peak instead of 7 s and 770 MB). A line starting "Table N" or "Таблица N" sends the page too: monospace columns come back as one line and icon cells as none, so the layout alone misses those tables.
   - Each detected table's cells are filled with the text layer under the cell, so cell text has no OCR errors. Vision bounds a cell by its pixels and can cut a last glyph or digit off ("85.0 / 8"); when its own reading of the cell runs on, the cell is widened up to its neighbour and the wider text is kept only if that reading confirms it. A detected table with a mostly empty column is discarded and its text lines are kept.
3. **Structure.**
   - Running headers and footers are dropped: small lines in the top or bottom 8% that repeat, digits ignored, on at least 10% of pages, plus margin lines carrying the page's number or label. A larger margin line counts only by its exact text ("This publication is available free of charge…" on every page of NIST SP 800-63B), so "Chapter 3" and "Chapter 4" stay headings. Sideways text in the outer 12% of the page width (the arXiv stamp, watermarks) is dropped.
   - Headings, in order of trust:
     1. The bookmark outline, when at least half of its entries are found as lines starting on their destination page (titles compared without section numbers, wrapped titles joined). Then the outline is the structure; a larger line under an outline heading, set smaller than it, nests one level below (outlines often stop above the smallest headings). Other large lines aren't headings: notices, figure labels.
     2. Without a usable outline, section numbers: "3.2.1 Title" is level 3 when the number continues the document's sequence (2.1 after 2, 3 after 2.4), so table rows and numbered lists don't qualify. Single-level numbers need a size at least 5% above body; deeper ones may be body size (PDFKit drops the bold of embedded Type 1 fonts, so papers' subsections can't be found by weight). "Appendix A", "A.1", and a bare capital set larger than body once numbered sections have appeared ("A Additional Details"), start their own sequence; a line is only taken as continuing a sequence once it is accepted, so a reference "A. Radford" doesn't reset it.
     3. Typography: in Balanced and Agent-Ready, the dominant point size of each line (from `PDFPage.attributedString`; line boxes grow with formulas, sub- and superscripts, which made formula lines headings); Fast uses line height. Sizes at least 15% above body used at least three times rank. The largest size on the first two pages, used once there (a wrapped title counts once), is the title (level 1) and pushes everything else one level down. A body-size line set entirely in bold is a heading one level below the deepest size heading, unless it runs into a lowercase continuation or is longer than 160 characters.
   - Lines inside an extracted figure, sideways lines and table-of-contents lines with dot leaders are never headings. Levels are shifted so the top one is 1.
   - Two-column pages: a gutter with columns side by side is found in the middle 40% of the text area, tolerating a few crossing lines such as a title or the last line of an abstract. Each band is read left column first.
   - Paragraphs join wrapped lines. A line-end hyphen is kept and joined without a space: "well-known" can't be told from a hyphenated word without a dictionary, and a kept character beats a deleted one. Soft hyphens (U+00AD) are removed. Bulleted and numbered items become list items; numbered ones keep their numbers.
   - Link annotations become inline links when their anchor text, at least 4 characters, is found as a whole word on the page; the rest go to `index.json`. `(`, `)` and spaces in the URL are percent-encoded.
   - Text is escaped so it never becomes Markdown structure: `\`, `*`, backticks, and `_` at word edges everywhere; `<tag`; and a leading `#`, `>`, `+`, `|`, `[`, `=`, `~`, `-` (before a space, `-` or the end) and `1.`.
   - The bookmark outline (`index.json` outline entries) is read at most 32 levels deep and 20,000 nodes far: the walk recurses, and 3,000 nested bookmarks in a file overflowed the stack of the concurrency thread running it, crashing the app, CLI or MCP server.
4. **Warnings, all with page numbers:**
   - OCR pages;
   - garbled text layers;
   - pages missing because OCR was off;
   - pages with no text even after OCR;
   - detected tables (check against the page);
   - pages with at least 4 math symbols (kept as plain Unicode text; no LaTeX is produced).

### Figures (`PDFAssetExtractor`)

Agent-Ready extracts the document's figures into `assets/` and references them from the Markdown in reading order (`![Figure on page N](assets/page-012-figure-01.jpg)`; chunks widen the path to `../assets/…`). Fast and Balanced publish a bare `.md` that can't carry an assets folder, so they extract nothing. Nothing about a figure is described or invented — the pixels are preserved for whatever needs to look at them.

- The page's content stream is walked by a C scanner (`Sources/CGPDFShim`): the macOS 26 SDK dropped the CGPDFScanner API from Swift, so the shim re-exposes it as plain C data. It tracks the graphics state (`q`/`Q`/`cm`), so image XObjects land with their placement rectangle, and painted paths and shadings land as bounding boxes. Form XObjects are followed recursively (16 levels): Quartz wraps image draws in forms, so without recursion most macOS-made PDFs would yield nothing.
- Embedded rasters: a DCT stream with no SMask, Mask, Decode array or ImageMask flag is written out byte for byte as `.jpg`. Everything else (flate, masked, stencil, exotic colour spaces) is rendered from the page at the placement's native resolution (image pixels ≥ 1 per source pixel, capped at 4,096 px) as PNG, so masks and colour handling come from the renderer.
- Deduplication is by stream content hash: one file per distinct image, every placement references it, `index.json` lists all pages. An image placed on more than 25% of the pages (a logo, a section tab) keeps its file and its first reference; only the repeats are dropped. Page count alone can't tell decoration from a diagram the document repeats, so the figure stays reachable from the Markdown either way.
- Strips and tiles: producers often cut one picture into strips or tiles. Placements that touch (within 1.5 pt) and overlap by less than half of the smaller one are grouped and rendered as one region at the pieces' native resolution (2–8×, ≤ 4,096 px); a photo on a panel overlaps it fully and stays separate. On a 305-page, 10 MB textbook (release build, Agent-Ready) these rules and the skips below took the asset count from 2,482 to 422; time went from 106 s to 102.5 s and the peak memory footprint from 690 MB to 595 MB (one run each after the change; footprint varied 595–736 MB across runs while tuning).
- Skipped as non-figures: images under 32×32 pixels; images with a side under 16 px or an aspect over 20:1 (rules, borders, leftover strips); placements under 0.5% of the page that are also under 100 px (icons, inline logos); placements covering ≥ 95% of the page (that's the scan or the background, and the page's own text/OCR already covers it); images and groups with two or more paragraph-length lines on top (a background or panel behind prose); images that come out as one flat colour or with nothing darker than near-white (spacers, filled boxes, paper-texture strips), judged on a 128×128 reduction where a 1-px line still registers; vector regions with an aspect over 20:1.
- Vector figures: painted-path boxes are clustered (union-find, grown 12 pt; thin lines participate as bridges but can't qualify a cluster alone). A cluster becomes a region when it covers 3–85% of the page, contains a box with real extent in both dimensions, and doesn't hold two or more paragraph-length text lines (that's a panel behind prose). A cluster of at most three boxes with any text line on it is a code block or a callout (a fill and a frame), and its text is already in the Markdown: RFC 9110 went from 55 such assets to 1, NIST SP 800-63B from 88 to 17. Pages where Vision read a table are excluded — their grids of rules belong to the table. A page that only looked tabular keeps its figures: skipping those lost ResNet's architecture diagram and training curves. Clustering sweeps the boxes by `minX` and stops after 50 million box comparisons (about 0.1 s); a page that needs more gets no vector figures and the over-budget warning below. Before the sweep a page of 100,000 overlapping boxes took 10 s. Regions render to PNG at ≈1,400 px on the long side (2–4× PDF resolution), at most 4 per page.
- Encrypted PDFs get no figures: CGPDF has no unlock API, so content streams stay unreadable even when PDFKit opened the file with a password. The conversion carries a warning instead.
- Scan budgets per page (`CGPDFShim`): forms nest at most 16 deep, a form already being scanned isn't entered again (a self-drawing form), and a page follows at most 2,048 form calls (32 per form), 2,048 image draws, 100,000 painted paths and 256 MB of image bytes. A page over budget gets the warning "This page draws more than the figure scan follows; some figures may be missing." An image stream drawn again on the same page reuses its bytes instead of copying them.
- Files are written to a scratch folder as they are found (memory stays bounded on image-heavy documents), then copied into the package; `manifest.json` lists every asset with its hash. Asset names and bytes are deterministic, so packages stay byte-identical for the same input.

Known limitations:
- Unnumbered headings set in body size are detected only by bold, which PDFKit loses for many embedded fonts; Fast doesn't read fonts at all.
- Pages with three or more columns are read as two or as one.
- Formulas lose their 2D layout.
- Images drawn inside inline (BI/ID/EI) content streams aren't extracted (rare, and always small).
- Without an outline or numbering, the heading level of a size depends on how often the size is used, and an author line set larger than the body is a heading.

### Package, cache and output

- The package is `document.md` (with `<!-- page N -->` before every page, including pages without text), `index.json`, `manifest.json` and `chunks/cNNNN.md`. The formats are in `skills/nokren/references/package-format.md`.
- Chunks split at the two top heading levels present and at block boundaries past `chunkTokens` (1,500).
- Ids follow document order, and nothing contains a timestamp, so the same bytes, options and `engineVersion` give byte-identical files. Bump `DocumentPackage.engineVersion` when output for the same input changes.
- Cache: `~/Library/Caches/Nokren/documents/<sha256(source sha256 | file name | options JSON | engine version)>/`, built in `.staging-<uuid>` and renamed in one step.
  - The file name is in the key because the package records it.
  - Lifecycle: `DocumentCache`. Limits are `NokrenSettings.documentCache` (default 2 GB and 30 days unused; 0 turns a limit off), set in Settings › General. The CLI reads the same limits from the app's defaults (`app.nokren.Nokren`, `settings.v1`).
  - Policy (`applyPolicy`): damaged packages (no `manifest.json`) and packages unused for longer than the age limit go first, then the least recently used until the total is under the size limit. "Used" is the package folder's modification time, set at build and on every cache hit. A package larger than the limit is evicted right after the job that built it; the published copy is unaffected. Runs at app launch, after every document job, when the limits change, and after each `nokren doc convert`; `clear` (Settings, `nokren doc cache clear`) removes everything not in use.
  - Leases: whoever reads, copies or builds a package holds a shared `flock` on `<key>.lock`, taken before checking that the package exists and held until the reads are done (`DocumentConverter.CachedPackage.lease`; the CLI keeps its leases until exit). Cleanup takes it exclusively and non-blocking and skips a package in use, so the app and the CLI never remove each other's packages. Eviction renames the package to `.trash-<uuid>` before deleting it and unlinks the lock file while holding it; `lock` checks after `flock` that the path still names the locked inode, so a lock on an unlinked file is never taken as valid. `.cleanup.lock` serializes cleaners: `applyPolicy` skips its run when another is in progress, `clear` waits.
  - Only folders named by a 64-hex key, their `.lock` files, `.staging-*` and `.trash-*` are touched. Symlinks are never followed or counted. Originals and published output are outside the cache and never touched.
  - Leftovers: `.trash-*` (an interrupted delete), `.staging-*` older than an hour (a killed build; a live build writes its staging folder in seconds), lock files without a package, and `nokren-assets-*` figure scratch folders in the temporary directory unchanged for a day. A failed or cancelled build removes its own staging folder, scratch folder and lock file.
  - The cache holds plaintext. A cache hit for an encrypted PDF still requires the password (unlock check on every call; a source PDFKit can no longer open fails closed), and the cache lives in the user's own Library. Passwords are never written to the cache, settings or history (`DocumentCacheTests` checks every cache file).
- Publishing: Fast and Balanced copy `document.md` to `<name>.md`. Agent-Ready copies the package to the `<name> Markdown/` folder. Both go through `OutputFile.commit`, so nothing is overwritten (`name 2.md`). The PDF is only read.
- Passwords are not part of `DocumentConversionRequest`, because specs are saved in history. The CLI passes `--password` straight to the extractor. The app can't open locked PDFs yet.
- Section ids map to a heading line plus its occurrence number (`Section.occurrence`), so repeated titles ("Example") read the right section.
- CLI: PDFKit logs every `attributedString` call through NSLog. The `doc` commands therefore point fd 2 at /dev/null and write their own messages to a saved copy of stderr. `NOKREN_DEBUG=1` keeps library output and crash messages visible.
- `TokenEstimate` approximates tokens from character counts per script: Latin 3.5, Cyrillic 2.4, other 1.5 characters per token, plus 0.1 per word. It was calibrated against a byte-level BPE tokenizer (Whisper's 50,257-token GPT-2-family tokenizer, already on disk). On the three test manuals the estimate was within 10% of that tokenizer. Modern LLM tokenizers have 100–200k vocabularies and produce fewer tokens, especially for Cyrillic.

Measurements (release build; `DocumentTokenTests` has the token table):

| Document | Mode | Time | Peak memory |
|---|---|---|---|
| DaVinci Resolve manual, 4,351 pages, 183 MB | Fast | 12.5 s | 604 MB |
| DaVinci Resolve manual, 4,351 pages, 183 MB | Agent-Ready (81 table pages) | 69 s | 616 MB |
| Fusion SDK manual, 145 pages (28 table pages) | Agent-Ready | 8.1 s | 266 MB |
| macOS licence (RU), 20 pages | Agent-Ready | 0.3 s | 25 MB |

| Document | Plain text (PDFKit) | Markdown | Section listing | Listing + one section |
|---|---|---|---|---|
| Fusion SDK (EN, 145 p.) | 75,132 | 69,647 (93%) | 1,859 | 2,187 (3%) |
| macOS licence (RU, 20 p.) | 32,877 | 31,907 (97%) | 1,861 | 2,751 (8%) |
| Xcode Acknowledgments (EN, 231 p.) | 197,959 | 191,571 (97%) | 10,862 | 11,202 (6%) |

These are tokens of the byte-level BPE above. Markdown costs about the same as plain text: headers and footers go, structure markers come in. The saving comes from reading only what a task needs.

## Media conversion

`MediaConverter` (`JobSpec.convertMedia`) extracts audio and converts video through the system-discovered ffmpeg/ffprobe. One operation flow, same as everything else: probe (`ffprobe -print_format json`) for duration, codecs and frame rate, then encode to a hidden temp file in the destination and publish with `OutputFile.commit`.

- Stream copy first: audio extraction copies the source codec when the target container accepts it (AAC → m4a, MP3, FLAC, PCM → WAV, Opus); otherwise it re-encodes. Video copy is opt-in (`--copy`) and only when the source codec fits the container and no height cap applies. Copied jobs say so in their outcome notes.
- Video encoding uses VideoToolbox (`h264_videotoolbox` / `hevc_videotoolbox`) with `-hwaccel videotoolbox` decoding: frames come back to system memory, so `scale` and autorotation keep working, and codecs VideoToolbox can't decode fall back to software. On a 120 s 1080p H.264 source this cut ffmpeg's CPU time from 22 s to 5.5 s at the same speed (the encoder is the limit) and the same VMAF. WebM forces VP9 via libvpx (WebM only accepts VP8/VP9/AV1 and Opus/Vorbis audio — AAC audio in a WebM job is re-encoded to Opus). Bitrate comes from a bits-per-pixel table (quality preset × codec × post-scale dimensions), never a fixed number.
- Progress: `-progress pipe:1` on stdout, one update per block (the `progress=` line ends it); `out_time_us / duration` is the fraction, `total_size` deltas (at least 0.5 s apart) give the byte rate. Fraction and rate travel in the same update: separate ones made the speed drop to zero between ticks. Cancellation is ProcessRunner's SIGINT → SIGKILL tree; a cancelled job leaves no temp file.
- Errors: unreadable files and missing audio streams get human messages; ffmpeg failures keep the stderr tail for the inspector log. Quitting with an intake sheet open cancels termination once — standard macOS sheet behavior.

## Images

`ImageConverter` uses ImageIO for every format except WebP, which goes through libwebp + mux (`WebPEncoder`). ImageIO cannot *write* WebP on this system (verified: `CGImageDestinationCopyTypeIdentifiers()` has no WebP entry on macOS 26), so libwebp stays.

Performance (36 MP HEIC photo, M-series, profiling harness in `WebPProfileTests`, `NOKREN_PROFILE=1`): decode ~0.1 s, RGBA preparation ~0.1 s, encode ~1.7 s at q0.82 / ~6.5 s at q0.90, peak footprint ≈ one RGBA copy of the image (~140 MB). This requires libwebp compiled with `-O3` (see `Vendored/libwebp`); at SwiftPM's default Debug flags the same encode takes ~20× longer. Multithreaded encoding (`WEBP_USE_THREAD`) was measured on Homebrew cwebp as a no-op for lossy photo encode and is not enabled.

- Resizing and orientation baking use `CGImageSourceCreateThumbnailAtIndex` with `CreateThumbnailWithTransform`. Without a resize, pixels are copied as-is and the EXIF orientation tag is kept, except for WebP, which always gets rotated pixels because viewers ignore its orientation.
- Color: the source RGB color space is kept and embedded (Display P3 stays P3, including WebP via an ICCP chunk). Non-RGB sources are converted to sRGB for WebP.
- Alpha: formats without alpha (JPEG) are composited onto white.
- Pixel check (`hasPixelData`): HEIC/AVIF decoders return an empty image without IOSurface (agent sandboxes), so every source except JPEG and PNG is checked for real pixels before encoding. JPEG and PNG decode in software and are skipped (verified under a Seatbelt profile that denies `IOSurfaceRootUserClient`): the check decoded a large JPEG a second time, 0.45 s of 1.2 s for a 48 MP JPEG → JPEG.
- Metadata `strip` (default) writes only orientation and the ICC profile. `keep` copies EXIF/GPS/IPTC/TIFF/Apple dictionaries; for WebP it writes the source metadata as XMP with `tiff:Orientation` removed.
- Animated sources: only the first frame is converted, and the job outcome says so.

## File safety

- Results are written to a hidden temp file (`.nokren-<uuid>.<ext>`) in the destination folder and published with `renamex_np(..., RENAME_EXCL)`. On volumes without `RENAME_EXCL` (exFAT, FAT, some SMB) the name is reserved with `open(O_CREAT|O_EXCL)` and the temp file is renamed over that placeholder. Existing files are never replaced; collisions get Finder-style names (`photo 2.jpg`). Originals are never modified.
- A decoded image whose data provider yields no bytes fails the job with `ImageConversionError.noPixelData` instead of encoding a blank. This is what ImageIO returns for HEIC and AVIF when the process can't open `IOSurfaceRootUserClient`, which Codex's Seatbelt profile (`workspace-write`, 0.166) denies: the image has the right size (the thumbnail path even reports 511×510 for a 512 target) and no error is raised, so before this check the job "succeeded" with an all-transparent WebP. Confirmed on 2026-11-23 by bisecting with `sandbox-exec`: denying `AppleAVDUserClient` (hardware HEVC) or `AGXDeviceUserClient` doesn't matter, denying `IOSurfaceRootUserClient` alone reproduces it; JPEG and PNG decode correctly under the same profile. The check copies one row (a cropped image), so it stays cheap for tiled HEIC. White, black and fully transparent images have bytes and pass. HEIC and AVIF *encoding* under the same denial fails at `CGImageDestinationFinalize`, reported as `encodeFailed` with the sandbox hint. Regression: `ImageConverterTests.heicUnderASandboxWithoutIOSurfaceFailsInsteadOfWritingABlank` runs the CLI under that profile.
- Under the same sandbox LaunchServices is unreachable, so `UTType` maps every extension to a dynamic type and `InputClassifier` classifies nothing. The CLI doesn't classify inputs; the MCP tools do and then answer that the type database is unreachable (`InputClassifier.typeDatabaseAvailable`), instead of "isn't an image file". This only matters when the server process itself runs inside such a sandbox.
- Image jobs check for cancellation right before publishing, so a cancelled conversion leaves no file. WebP sources whose output would exceed 16383 px are rejected before decoding.
- Moving across volumes (staging on the system disk, destination on an external drive) copies to a temp file in the destination first, then renames exclusively.
- Download filename templates may not be absolute, start with `~`, or contain `..`.

## Support reminder

Nokren is free with every feature; supporting development is optional and the app works the same either way. The only prompt is one inline card at the foot of the main window's sidebar (`SupportReminderCard`): no dialog, notification, banner or menu bar entry.

- `SupportReminderPolicy` (NokrenCore) holds every threshold: 21 days since the first finished operation, 10 distinct active days, 15 finished operations, at most one appearance per 90 days, 180 days after "Not now". "Never Show Again" and "Support Development" set `suppressed` for good. It is never due while a job is queued or running, and the card hides as soon as one starts.
- `SupportUsage` counts only successfully finished jobs (downloads, conversions, transcriptions, documents); an active day is a local calendar day with one. Time the app is open counts for nothing. Link cleaning and MCP jobs aren't counted: the first is passive, the second is an agent's work.
- Every app surface (window, menu bar, Finder Services, browser extension) runs jobs through `AppModel.queue`, whose `onFinish` records the job id once; ids already counted are ignored (the last 256 are kept). The CLI records its own successful jobs. MCP doesn't record.
- `SupportUsageStore` is one JSON file, `~/Library/Application Support/Nokren/support.json`, shared by the app and the CLI. Each change is a read-modify-write under `flock` on `support.json.lock`, so concurrent processes don't lose counts; a damaged file starts over. `NOKREN_SUPPORT_FILE` redirects it, and every test that runs the CLI sets it to a temporary file. Nothing in it leaves the Mac.
- The destination is the `NokrenSupportURL` Info.plist key, from the build setting `NOKREN_SUPPORT_URL` (empty in project.yml). `SupportDestination` accepts only an https URL. Without one, the card never appears and Settings → General → Support Nokren shows the free-software note without a button, so a build without a configured provider has no dead control.
- An appearance is recorded when the card first renders; it then stays available for that launch (hidden while jobs run) and won't return for 90 days.

## Distribution

Not sandboxed: Nokren runs external binaries and writes to arbitrary user-chosen folders. Target is Developer ID + notarization with the hardened runtime. `scripts/release/build.sh` builds the universal app with the CLI and the Agent Skill inside and signs it; `scripts/release/verify.sh` checks the bundle (distribution.md). Not done yet: a Developer ID identity and notary credentials (signing, notarization and Gatekeeper are BLOCKED), bundled LGPL ffmpeg, an update mechanism. What is stored and what goes online: privacy.md.

## UI

Requires macOS 26: the UI is built on system Liquid Glass components rather than fallbacks for older systems.

Layout follows a torrent client: `NavigationSplitView` with a filter sidebar (All, Active, Completed, Stopped, Failed; Downloads, Images, Media, Documents, with counts), a `Table` of transfers (Name, Size, Progress, Status, Speed, ETA, Saved, Added; sortable, multi-select, columns hideable and persisted via `TableColumnCustomization`), and an `.inspector` with the selected transfer's files, source, settings and log. `Transfer` flattens a live `Job` or a `HistoryEntry` into one row; actions (Stop, Retry, Show in Finder, Remove) work on the selection and never delete files.

Labels that change on every progress tick (percentages, speeds) have no `numericText` content transition: drawn through CoreGraphics, the rolling digits filled its glyph cache (`CGGlyphBuilderLockBitmaps`, ~270 MB after one 12 s video conversion) and kept the main thread at about half a core.

Adding works like "Add Torrent": a link (toolbar, ⌘L, ⌘V anywhere), files opened from Finder, or a drop anywhere on the window opens a sheet (`IntakeSheet`) with the options. Changes there are written straight to `SettingsStore`, so the last choice becomes the default.

### Results

A finished job's outputs are actionable. `ResultFile.inspect` (NokrenCore) checks one output on disk: `available`, `moved`, `missing`, `volumeUnavailable(name)` (path under an unmounted `/Volumes/<name>`) or `noPermission`, plus its `Kind` judged from the file itself (type from the extension, `%PDF-` bytes for yt-dlp's `.unknown_video`, a folder with `document.md` + `manifest.json` is an Agent-Ready package). `ResultOperation.available(for:)` maps a kind to follow-up operations of existing engines (image → convert/resize; video → extract audio, convert, transcribe; audio → convert, transcribe; PDF → Markdown); `inputs(from:)` keeps only usable, compatible files, so a mixed multi-selection offers each operation for the files it fits.

- `AppModel.results` caches checks per job. Checks run off the main thread at launch, after each job finishes and on `didBecomeActive`; a per-job check counter drops a slower, older check. Actions re-check the path right before acting and show an alert for a file that is gone. A job stays `Done` when its files are gone; the status reads Missing.
- Moved and renamed outputs: `HistoryEntry.bookmarks` holds a minimal bookmark for the first 4 outputs, resolved only when the recorded path is missing, without UI or mounting. A bookmark that resolves into a Trash counts as deleted. 300 entries with 4 outputs each make history.json about 2.1 MB (300 KB without bookmarks) and a save about 5.6 ms instead of 2.4 ms (debug build).
- Follow-up operations open the existing sheet (`Intake`, with `MediaSheet.Mode` preselected) with the output as input, so the user's presets apply and engines write a new file next to it (`OutputFile.commit`, never replacing). `Job.origin` / `HistoryEntry.origin` record the job whose output was the input, found by output path; old history without the field still loads. The inspector links "Made From" and "Used For" rows.
- One menu builder (`ResultMenu`) serves the table's context menu, the inspector's per-file menu, the menu bar panel and File › Result Actions. Double-click and ⌘↓ open, Space (table focus only) and ⌘Y toggle Quick Look, ⌘R shows in Finder, ⌘C copies the files. Drags offer file contents with a suggested name, so Finder copies and never moves the result. Removing a row never touches files.

### Responsive layout

The window minimum is 600×440 (`.windowResizability(.contentMinSize)` keeps it enforced); behavior at every width is derived from measured geometry, not fixed breakpoints:

- Column tiers: the table measures the width it actually received and sheds low-priority columns instead of pushing them off-screen. A tier shows only when all its columns fit at their minimum width plus about 17 pt of cell spacing each: Name, Progress and Status always; + Size and Speed from about 590 pt; all eight from about 800 pt. The user's per-column visibility choices (`TableColumnCustomization`) apply on top whenever a column is present. NSTableView fits its columns only when the frame changes, and a tier's columns arrive a pass after that, so a one-step resize (Zoom) left them clipped; `ColumnRefit` calls `sizeToFit()` once the tier changes. With the sidebar at 190 pt the window's minimum width is 640 pt, the narrowest at which the smallest tier fits (measured with AX: 0 clipped columns over one-step 640↔1300, Zoom and back, and 40 pt steps).
- Inspector: when the detail column is under 720 pt wide, the inspector stops competing for width — it is presented as a centered sheet instead of a trailing column. The narrow/wide decision is reconstructed from window, sidebar and split-visibility state, never measured through the inspector itself, so opening the inspector can't flip the decision back and forth.
- Toolbar labels collapse to icons (`toolbarLabels(narrow:)`) below the same threshold; `.help` keeps the meanings discoverable.
- The status bar is a `ViewThatFits`: the completed count drops first, then the tool badges collapse to a single wrench icon, instead of truncating.

### Menu bar

A `MenuBarExtra` (window style) shares the one `AppModel` with the app: active jobs with live progress, aggregate speed, quick link add (`InputClassifier` validates the URL), quick image conversion with the saved preset, recent results with Show in Finder and Retry, Stop for running jobs, and Open Nokren (`openWindow(id: "main")`, captured by `MainView`). The Dock icon and activation policy are untouched. `SceneBuilder` doesn't allow conditionally including scenes, so the extra is always present.

### Finder integration (Services) and Shortcuts

Four `NSServices` entries in Info.plist appear as Quick Actions in Finder. Services are delivered to the running app process by pbs, so `ServiceProvider` shares `JobQueue`, settings and history with the window — there is no second conversion engine and no extension lifecycle. Every immediate action goes through `AppModel.startQuickJobs`, which sends each file to its engine with the saved settings:

- "Convert with Nokren" (images, audio, video) converts immediately: images with the saved image preset, media with the saved media options (convert video or extract audio). Destinations follow settings (next to the originals by default). Originals are never modified; collisions get Finder-style "name 2" names from `OutputFile.place`.
- "Convert with Nokren…" (images, media, PDFs) opens the main window with the matching sheet preloaded, for changing options first.
- "Convert to Markdown with Nokren" converts the selected PDFs with the saved document options.
- "Transcribe with Nokren" transcribes audio and video with the saved model, language and formats. A missing model fails the job with the message that says to download it; nothing is downloaded implicitly.

The Shortcuts actions (`App/Shell/FileIntents.swift`) are the same path: Convert Files, Transcribe and Download Video or Audio call `startQuickJobs`/`startQuickDownloads`, wait on `JobQueue.finished(_:)` for their own jobs and return the output files, so a shortcut can pass them on. Cancelling the shortcut cancels its jobs. Inputs must be files on disk (`IntentFile.fileURL`); a shortcut's in-memory data is refused instead of being written somewhere first. Clean Link stays synchronous and offline.

Jobs started from the menu bar or a service are marked background; `Notifier` asks for notification authorization on first use and posts grouped completion/failure banners (`threadIdentifier`), because the user isn't looking at the table. Registration happens in `applicationDidFinishLaunching` via `NSApp.servicesProvider`; pbs discovers the entries after `pbs -update` (automatic at login).

Rules:

- Accent color: `Color.accentColor` / inherited tint only, never a hard-coded tint. macOS applies the user's accent from System Settings and uses the app's `AccentColor` asset (signal orange, with dark and high-contrast variants) only when the user picks Multicolor.
- Liquid Glass comes from standard components (toolbar groups, sidebar, sheets, `.glass` / `.glassProminent` buttons). Custom glass is limited to the floating status bar and the drop overlay.
- The status bar uses `safeAreaInset`, not `safeAreaBar`: the scroll edge effect draws broken bands over `NSTableView` on macOS 27.
- Status is never color-only: symbol + word; color goes on the symbol so text stays legible on a selected row.
- System font throughout; numbers use `.monospacedDigit()`.
- Motion is critically damped (`Theme.motion`); Reduce Motion turns transitions into short cross-fades.
- Files opened from Finder arrive through `AppDelegate.application(_:open:)`; SwiftUI's `onOpenURL` only delivers the first of several files.
