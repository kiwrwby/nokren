# Privacy

Nokren has no accounts, analytics, telemetry, crash reporting or ads, and no server of its own. Files are processed on this Mac. This page lists everything it stores and every network connection it makes, so a release can be checked against it.

## Network

Nokren connects only when an operation needs it and the user (or an agent the user runs) started that operation:

| When | Where | What is sent |
|---|---|---|
| A download (app, menu bar, browser extension, `nokren download`, `nokren_download_media`) | The site of the link, through yt-dlp | What yt-dlp sends to fetch that page and its media |
| Article or PDF link from the browser extension | The page's site | A plain HTTP request for that URL |
| Installing or updating yt-dlp (Settings → Tools, `nokren tools install`) | github.com (yt-dlp releases) | Requests for the release and its `SHA2-256SUMS` |
| Installing ffmpeg with the Install with Homebrew button (only offered when Homebrew is installed) | Homebrew's own servers, by `brew install ffmpeg` | What Homebrew sends; Nokren turns off its auto-update for this run, the user's Homebrew settings (analytics included) apply |
| Downloading the speaker identification model (its Download button, a transcription with speaker labels under Automatic, `nokren models download speakers`, `--speakers` with `--download-model`, `identify_speakers` with `allow_model_download`) | huggingface.co | The file listings of three folders of `argmaxinc/speakerkit-coreml` at one pinned commit, and their files; no token. Offline Only blocks it. |
| Downloading a transcription model (the Download button, Add from Hugging Face, `--download-model`, `nokren models download`, `allow_model_download`, or a job under the Automatic policy) | huggingface.co | The model's file listing and files at the chosen revision; no token. Offline Only blocks all of these. |

Transcription, image, audio, video and PDF conversion, OCR, link cleaning and the support reminder make no network requests (transcription was checked with all network denied by `sandbox-exec`). Opening the app makes none either. Downloads started from the browser are confined to public addresses (see browser-extension.md, Downloads and fetches started from the browser).

## Stored on this Mac

| What | Where | Removed by |
|---|---|---|
| Settings | `UserDefaults` of `app.nokren.Nokren`, key `settings.v1` | Deleting the app's preferences |
| Job history (titles, output paths, failure messages, the job's options) | `~/Library/Application Support/Nokren/history.json`, latest 300 finished and 1,000 interrupted jobs | Remove in the app; deleting the file |
| Jobs that haven't finished (titles, sources, options), to list them after a crash | `~/Library/Application Support/Nokren/unfinished.json` | Moves into the history at the next launch; removing the jobs |
| Where unfinished outputs are (folder path, volume, creation time), to clean them up after a crash | `~/Library/Application Support/Nokren/temporary/` | Each record goes with its folder, at the latest after 180 days |
| Support reminder counts (date of first use, active days, number of finished jobs, recent job ids, when the note was shown or dismissed) | `~/Library/Application Support/Nokren/support.json` | Deleting the file (the note may then appear again later) |
| Transcription models and the speaker model | `~/Library/Application Support/Nokren/models/` (the speaker model in `speakerkit-pyannote-v3/`) | Deleting the folder, or Delete in Settings → Transcription |
| yt-dlp | `~/Library/Application Support/Nokren/bin/` | Deleting the folder |
| Browser bridge socket | `~/Library/Application Support/Nokren/Bridge/` | Recreated at launch |
| Document cache (converted PDFs) | `~/Library/Caches/Nokren/documents/` | Settings → General → clear, or its size limit |
| Download and browser staging | `~/Library/Caches/Nokren/downloads/`, `…/browser/` | Removed when the job ends or at the next launch |
| Native messaging host manifests | `NativeMessagingHosts/app.nokren.browser.json` in each installed browser's folder under `~/Library/Application Support` | Settings → Browser Extension off |

Passwords of PDFs are never written anywhere; the app holds them in memory until the conversion ends. The converted text of a protected PDF is in the output and in the document cache, unencrypted.

Speaker identification keeps nothing about a voice: SpeakerKit's embeddings live in memory for one recording and are dropped with it, so the same person in two recordings isn't linked. Speaker names typed for a transcription are part of that job's options in the history and in the outputs.

Nothing in these files is sent anywhere. Outputs are written where the user chose (next to the original by default) and originals are never modified.

## Agents

`nokren mcp serve` runs only when an agent client starts it. It reads and writes only inside the folders it was given (`--root`), logs no arguments, URLs or file contents, and keeps job state in memory only. See mcp.md, Access policy.
