# Research notes

Checked on 2026-11-21 via the GitHub API and source reading. Only findings that changed a Nokren decision are listed.

## Layout: core package + CLI + app

- **Dinky** (MIT) keeps its engine in a SwiftPM package (`DinkyCoreImage`) with the app and a `dinky` CLI on top. **mediashift** (MIT) splits the same way (`ConversionCore`/`ConversionKit` + CLI + app).
- **Dogubako** (AGPL, not reusable) defines each tool once as a spec and generates CLI, HTTP and MCP surfaces from it.
- Decision: `NokrenCore` package with `JobSpec` as the single operation description; app, `nokren` CLI and future App Intents/Raycast all enqueue `JobSpec`s into the same `JobEngine`.

## yt-dlp

- **Downer** (MIT) downloads `yt-dlp_macos` from the latest release, verifies it against `SHA2-256SUMS`, installs atomically into its own bin dir, runs yt-dlp in an empty working directory, and passes `--js-runtimes deno:<path>`. It parses the human `[download] 42.3%` output with regexes; its issues are dominated by outdated yt-dlp and missing JS runtime.
- Nokren does the same install/verify flow (`YTDLPInstaller`), but parses a machine-readable `--progress-template` and `--print before_dl:/after_move:` lines (`YTDLP.parse`).
- Since 2025.11 yt-dlp needs an external JS runtime for full YouTube support. `Toolchain.discover()` picks deno, then node, then bun.
- `SHA2-256SUMS.sig` (GPG) exists; Nokren currently trusts HTTPS to github.com plus the SHA-256 file. Signature verification is in the backlog.
- Found while testing: pointed at a folder that already contains `Title [id].webm`, an audio-only run treats that file as "already downloaded", extracts audio from it and deletes it. Nokren therefore never lets yt-dlp write into the user's folder (see architecture.md, "Downloads").

## Images

- ImageIO on macOS 27 encodes JPEG, PNG, HEIC, AVIF, TIFF, GIF; it decodes but does not encode WebP.
- **mediashift** produces WebP via ffmpeg and loses EXIF and ICC. **tossy** bundles `cwebp`. **Clop** (GPL, commits paused) shells out to pngquant/jpegoptim/gifsicle/cwebp; its comments document bugs from chaining those tools (lost HDR gain maps, first-frame-only GIF→WebP).
- Decision: ImageIO for everything except WebP; WebP via `SDWebImage/libwebp-Xcode` 1.6.0 (BSD-3, includes mux) so ICC and XMP chunks survive. No GPL optimizers.

## Speech-to-text

| | WhisperKit (argmax-oss-swift) | FluidAudio | whisper.cpp |
|---|---|---|---|
| License | MIT | Apache-2.0 | MIT |
| SPM | yes | yes | no root package |
| Models | Core ML, auto-download from Hugging Face | Parakeet TDT v3, auto-download | ggml files, manual |
| Russian | yes | claimed for Parakeet v3, not verified | yes |

Apple `SpeechTranscriber` (macOS 26+) needs no shipped model; Russian support is unclear and must be checked at runtime with `SpeechTranscriber.supportedLocales`.

Decision: WhisperKit is the engine behind `TranscriptionEngine` (see architecture.md, Transcription). Measured on a 22-minute Russian-dubbed episode (M-series Mac, debug build, VAD chunking, 4 workers): `base` 45 s wall, `small` 116 s wall; `small` is 77 s wall after `firstTokenLogProbThreshold` was disabled (fewer temperature fallbacks), and a 14-minute lecture takes 62 s (79 s with the old threshold, including audio extraction). Parakeet and SpeechTranscriber are not benchmarked.

## PDF to Markdown

Candidates for PDF → Markdown with structure, OCR, tables and page references:

| Engine | How it runs | Licence | Install footprint | Measured here |
|---|---|---|---|---|
| PDFKit + Vision (`RecognizeDocumentsRequest`, macOS 26) | In-process, system frameworks | Part of macOS | None | Yes |
| Docling | Python, PyTorch; layout and TableFormer models | MIT code; models published separately on Hugging Face | Python env with torch, ~GB, plus model downloads | No |
| Marker | Python, PyTorch, Surya OCR models | GPL-3.0 code; model weights under a licence with commercial-use limits | Same order as Docling | No |
| PyMuPDF4LLM | Python over MuPDF (C) | AGPL-3.0, or a commercial licence from Artifex | Small wheel, no models | No |
| poppler `pdftotext` | CLI | GPL | Homebrew | Used only as an independent reference for page and text checks |

Docling, Marker and PyMuPDF4LLM weren't benchmarked: each needs a Python environment and (except PyMuPDF4LLM) model downloads of a gigabyte or more, which this milestone didn't fetch. Their rows come from their own documentation and licences, not from runs on this machine.

Measured on this Mac (M-series, release build):
- The PDFKit text layer reads 300 pages of a 4,351-page manual in 0.5 s.
- `RecognizeDocumentsRequest` takes 0.2–0.3 s per page (English and dense Russian) once its models are compiled. The first use after install compiled them for 10–25 s.
- Cyrillic OCR on a synthetic scan was exact, including "ё".

Decision: the built-in engine is PDFKit for the text layer plus Vision for scanned pages and table structure, with no new dependencies and nothing downloaded. Marker's GPL code and restricted weights, and PyMuPDF's AGPL, rule them out for embedding in a distributable app. Docling is the candidate for an optional external backend, run as a separate process like yt-dlp, for complex layouts and LaTeX math. Adding it needs a benchmark on the same corpus first; see backlog.md.

## Launcher integration

- **Vorssaint** (GPL) has no plugin API or URL scheme that we found. Its Command Bar "script links" run an executable with the query as `argv[1]` and show stdout. The `nokren` CLI already fits: result paths on stdout, progress on stderr.
- Raycast: a script command or extension calling the same CLI. A `--json` output mode is in the backlog.
