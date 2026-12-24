# Changelog

**english** / [русский](CHANGELOG.ru.md) · [nokren](README.md)

## 0.1.1

- Settings has a sidebar with one pane per topic, and every output folder is in one list.
- File names are chosen from a list: title and ID, title, or a folder per channel. Custom still takes a yt-dlp template.
- Subtitle languages are chosen by name. Custom still takes yt-dlp codes.
- Transcription models are listed once, in Settings → Transcription.
- Settings → General and the occasional sidebar note link to GitHub Sponsors. Nokren stays free with every feature; support is voluntary and unlocks nothing.
- Finder services are on from the start; in 0.1.0 they had to be turned on in System Settings.
- Convert, Convert to Markdown and Transcribe from Finder no longer bring the Nokren window to the front.
- A dropped folder is read with its subfolders. Photo libraries and other packages are left alone.
- PDF to Markdown recognizes two-column tables with numbers, and tables Vision returns with an extra empty column.
- The drop overlay names everything it accepts.
- Settings has a button at the bottom of the sidebar.
- Sheets keep their height when a tab, format or preset changes; options that don't apply are dimmed instead of removed.
- Table columns no longer slide over each other when the inspector opens or closes, and progress bars no longer move when the sidebar filter changes.
- The Settings window is taller and scrolls to its edges.
- The inspector shows a file icon for folders and SRT files instead of an empty square.

## 0.1.0 — first public beta

First release. Everything below is new.

- Downloads with yt-dlp: video (H.264/AAC MP4 by default) or audio only, from the app, the menu bar, the browser extension, the CLI and the MCP server.
- Image conversion to JPEG, PNG, WebP, AVIF and HEIC with resizing and metadata removal.
- Audio and video conversion with ffmpeg (not bundled).
- PDF to Markdown with Fast, Balanced and Agent-Ready presets, on-device OCR and password-protected PDFs.
- On-device transcription with WhisperKit, with optional speaker identification.
- Link cleaning, also from the clipboard.
- Presets: chains of steps with retry from the failed step, also after a crash.
- Menu bar item, Finder Quick Actions, Share › Nokren, Shortcuts actions.
- Browser extension for Firefox and Chromium browsers (load unpacked).
- `nokren` CLI, MCP server limited to given folders, Agent Skill.
- 30 interface languages; English and Russian reviewed, the rest drafts.
- Crash recovery: unfinished jobs come back as Interrupted, and leftover partial files are removed.
- A move to another volume removes the source only after the copy is complete and verified.

Known limitations: ad hoc signature without notarization (Open Anyway once), no automatic updates, no Safari extension, no transcription on Intel Macs, not yet run on Intel Macs or on macOS 26.
