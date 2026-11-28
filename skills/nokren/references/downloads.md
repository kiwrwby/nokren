# Downloads: `nokren download`

```
nokren download [--audio] [--audio-format original|m4a|mp3|opus|flac] [--max-height N]
                [--no-compatible] [--subs] [--playlist] [--to DIR] URL...
```

Downloads video or audio from sites yt-dlp supports (YouTube, Vimeo, SoundCloud and many others). This is the one Nokren operation that uses the network. Requires yt-dlp (`nokren tools install`) and ffmpeg (`brew install ffmpeg`) for merging and audio extraction; see [install.md](install.md).

```bash
nokren download --max-height 1080 --to ~/Movies 'https://www.youtube.com/watch?v=jNQXAC9IVRw'
nokren download --audio --audio-format m4a --to ./out 'https://www.youtube.com/watch?v=jNQXAC9IVRw'
# → ./out/Me at the zoo [jNQXAC9IVRw].m4a
```

| Option | Effect |
|---|---|
| `--audio` | Audio only (best audio stream, extracted) |
| `--audio-format` | With `--audio`: `original` (default, no re-encode), `m4a`, `mp3`, `opus`, `flac` |
| `--max-height N` | Best video up to N pixels tall |
| `--no-compatible` | Best streams regardless of codec, usually VP9 or AV1 in WebM, which QuickTime can't open. Without it H.264 + AAC in MP4 is preferred (YouTube offers it up to 1080p); nothing is re-encoded. If the site has no H.264 at the requested height, the best stream is kept and a `note:` names its codec. `--compatible` is accepted and changes nothing. |
| `--subs` | Also write subtitles (`en.*`, `ru.*` when the site has them) |
| `--playlist` | A link to a video inside a playlist (`watch?v=…&list=…`) downloads the whole playlist. Without it only that video is downloaded; a link to the playlist page itself downloads every item either way. `--no-playlist` is accepted and changes nothing. |
| `--to DIR` | Destination. Default: the user's Downloads folder. |

Behaviour:

- Quote URLs: `&` and `?` mean something to the shell.
- Several URLs download three at a time. Each finished file's path is printed to stdout, one per line.
- Files are named `Title [id].ext`. An existing file is never replaced: the new one gets `name 2.ext`.
- yt-dlp works in a staging folder under `~/Library/Caches/Nokren/downloads/`; only finished files are moved to the destination. Re-running a failed download resumes it.
- A playlist where some items fail still exits 0 if any item finished, with `note: … Some items failed: …` on stderr.
- Downloading copyrighted material may be restricted. Download what the user asked for; don't go looking for more.

Errors (stderr `error: <host>: <message>`, exit 1) are rewritten from yt-dlp into plain language, for example "This site isn't supported by yt-dlp.", "This video is private.", "The site is rate-limiting downloads. Wait a bit and retry.", "The site refused the download (HTTP 403). Updating yt-dlp usually fixes this." See [errors.md](errors.md).
