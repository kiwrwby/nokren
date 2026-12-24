# Privacy

**english** / [русский](privacy.ru.md) · [nokren](../README.md)

Nokren processes files on your Mac. It has no accounts, ads, analytics, telemetry, crash reporter or backend.

**PDF passwords stay in memory.** Exported Markdown and cached text are **unencrypted**, even for a protected PDF. Clear the document cache in **Settings → Documents** or run `nokren doc cache clear`. This leaves your exports in place.

## Network

Opening the app, converting local files, OCR, cleaning links and showing the support reminder work offline. Speech recognition and speaker identification run locally once their models are installed.

| Action | Network activity |
|---|---|
| Download media from the app, extension, CLI or MCP | yt-dlp contacts the linked site and the services hosting its media. |
| Save an article | The extension passes the current page's HTML to Nokren. Images remain remote links that a Markdown viewer may fetch. |
| Convert a PDF from the browser | The browser can fetch an open PDF with your session and pass the bytes to Nokren. For a PDF link, Nokren fetches the URL without browser cookies or credentials. |
| Install or update yt-dlp | Nokren requests the binary and `SHA2-256SUMS` from GitHub Releases. |
| Install ffmpeg | The Homebrew button runs `brew install ffmpeg` with auto-update disabled. Your Homebrew settings, including analytics, apply. |
| Download a model | Nokren requests file lists and model files from Hugging Face without a token. Speech models use the selected revision and tokenizer. The speaker model uses a pinned revision of `argmaxinc/speakerkit-coreml`. |
| Open the support page | Your browser opens GitHub Sponsors. Nokren makes no request itself and adds nothing to the address: no usage counts, identifiers or referral tags. |

**Settings → Transcription → Model Downloads** applies to the app, CLI and MCP. **Always Ask** (default) requires a download request from you or [your agent](mcp.md#downloads). **Automatic** lets jobs fetch missing models. **Offline Only** blocks model downloads, including explicit requests from agents.

[Browser and MCP media downloads](browser-extension.md#downloads-and-fetches-started-from-the-browser) are restricted to public destinations.

## Stored on this Mac

These paths are relative to `~/Library/Application Support/Nokren/`.

| Data | Location | Retention |
|---|---|---|
| Job titles, paths, options and failures | `history.json` | Up to 300 finished and 1,000 interrupted jobs. Remove rows in the app to clear entries. |
| Pending jobs, including sources and options | `unfinished.json` | Restored to history at next launch for manual retry. |
| Temporary output locations and volume identifiers | `temporary/` | Removed with the temporary folder. Records for disconnected volumes wait up to 180 days. |
| First use, active days, successful jobs, recent job IDs and reminder dates | `support.json` | Never sent anywhere. Deleting the file resets the reminder. |
| Speech and speaker models | `models/` by default, including `speakerkit-pyannote-v3/` | Delete in **Settings → Transcription**. Changing the model folder leaves existing models in place. |
| yt-dlp | `bin/` | Until removed or replaced. |
| Browser socket | `Bridge/bridge.sock` | Recreated at launch. |

Outputs go next to the originals or in the folder you choose. Clearing history leaves those files alone.

Speaker embeddings last for one recording. Nokren doesn't link voices across recordings. Names you supply appear in the exported transcript.

### Caches, preferences and browser data

- Preferences use `UserDefaults` for `app.nokren.Nokren`, key `settings.v1`.
- Converted PDFs live in `~/Library/Caches/Nokren/documents/`. Defaults are 2 GB and 30 days since last use. [Eviction skips active documents](architecture.md#package-cache-and-output).
- Failed downloads can leave partial files in `~/Library/Caches/Nokren/downloads/` for retry. Launch cleanup removes unused staging folders after seven days. Under `~/Library/Caches/Nokren/browser/`, cleanup removes leftovers older than a day.
- The [Share extension](architecture.md#finder-share-menu-and-shortcuts) stages temporary inputs in its container. The app moves accepted copies to the download folder. Unclaimed copies become eligible for cleanup after a day.
- Each registered browser has a `NativeMessagingHosts/app.nokren.browser.json` manifest in its support folder. Turn off **Settings → Browser Extension** to remove this copy's registrations.

## Agents

An MCP client starts `nokren mcp serve` and receives tool results, which can include transcript text, document excerpts, paths and error logs. Choose the client's [allowed folders](mcp.md#access-policy) accordingly. The server keeps job state in memory, logs no tool arguments or file contents and shares the local document cache.
