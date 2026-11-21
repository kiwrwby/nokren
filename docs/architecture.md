# Architecture

## Targets

| Target | What it is |
|---|---|
| `NokrenCore` (SwiftPM library) | Operations, backends, job queue, settings, history. No UI. |
| `nokren` (SwiftPM executable) | CLI over `JobEngine`. |
| `Nokren` (Xcode app, generated from `project.yml` by XcodeGen) | SwiftUI shell over `NokrenCore`. |

`Nokren.xcodeproj` is generated and git-ignored: run `xcodegen generate` after adding or removing app files.

## Operation flow

`JobSpec` (Codable enum: `.download(DownloadRequest)`, `.convertImage(ImageConversionRequest)`) is the one description of an operation. Every surface builds a `JobSpec` and hands it to `JobEngine.run`, either directly (CLI) or through `JobQueue` (app).

`JobQueue` is the single owner of job state (`@MainActor @Observable`). Rules:

- Two lanes, `network` and `local`, with separate concurrency limits (3 downloads, half the cores for images), so a slow download never blocks a conversion.
- Each start increments `Job.attempt`. Progress and results carry the attempt; anything from an older attempt (cancelled, then retried) is dropped.
- Progress flows through an `AsyncStream` with a newest-only buffer, so the UI sees ordered, coalesced updates.
- Cancel marks the job cancelled immediately and cancels its task; `ProcessRunner` then sends SIGINT and, after 5 s, SIGKILL.

Queue state is runtime-only. `HistoryStore` persists finished jobs (≤ 300) to `~/Library/Application Support/Nokren/history.json`; `SettingsStore` persists `NokrenSettings` as JSON in `UserDefaults` (`settings.v1`).

## External tools

`Toolchain.discover()` runs before every download and resolves `yt-dlp`, `ffmpeg` and a JS runtime from `~/Library/Application Support/Nokren/bin`, then Homebrew paths, then `PATH`. It is never persisted. The managed directory comes first so updates installed by Nokren win over a stale Homebrew copy.

`ProcessRunner` always takes an argument array (no shell), closes stdin, and streams stdout/stderr line by line. yt-dlp is called with `--ignore-config`, from an empty working directory, and with `--` before the URL.

## Downloads

yt-dlp never writes into the user's folder. It downloads into `~/Library/Caches/Nokren/downloads/<sha256 of the request>/`; after a successful run `Downloader.publish` moves every finished file (including subtitles and template subfolders, excluding `.part`) into the destination with `OutputFile.place`.

Reason: given the real destination, yt-dlp treats a same-named existing file as "already downloaded", post-processes it and deletes it (observed: an audio-only run destroyed an existing video).

The staging folder is keyed by the request, so a retry after a failure resumes `.part` files. It is removed on success, on cancel, and on failure when empty.

Overall progress: `before_dl` prints `format_id`; the number of `+`-separated parts is the number of streams, and `DownloadProgressTracker` folds stream and playlist position into one fraction.

## Images

`ImageConverter` uses ImageIO for every format except WebP, which goes through libwebp + mux (`WebPEncoder`).

- Resizing and orientation baking use `CGImageSourceCreateThumbnailAtIndex` with `CreateThumbnailWithTransform`. Without a resize, pixels are copied as-is and the EXIF orientation tag is kept, except for WebP, which always gets rotated pixels because viewers ignore its orientation.
- Color: the source RGB color space is kept and embedded (Display P3 stays P3, including WebP via an ICCP chunk). Non-RGB sources are converted to sRGB for WebP.
- Alpha: formats without alpha (JPEG) are composited onto white.
- Metadata `strip` (default) writes only orientation and the ICC profile. `keep` copies EXIF/GPS/IPTC/TIFF/Apple dictionaries; for WebP it writes the source metadata as XMP with `tiff:Orientation` removed.
- Animated sources: only the first frame is converted, and the job outcome says so.

## File safety

- Results are written to a hidden temp file (`.nokren-<uuid>.<ext>`) in the destination folder and published with `renamex_np(..., RENAME_EXCL)`. Existing files are never replaced; collisions get Finder-style names (`photo 2.jpg`). Originals are never modified.
- Moving across volumes (staging on the system disk, destination on an external drive) copies to a temp file in the destination first, then renames exclusively.
- Download filename templates may not be absolute, start with `~`, or contain `..`.

## Distribution

Not sandboxed: Nokren runs external binaries and writes to arbitrary user-chosen folders. Target is Developer ID + notarization with the hardened runtime. Not done yet: signing identity, notarization, bundled LGPL ffmpeg.
