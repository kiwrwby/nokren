# Audio and video: `nokren audio`, `nokren video`

Both need ffmpeg and ffprobe on PATH or in Homebrew (`brew install ffmpeg`). Both write next to each source unless `--to DIR` is given, never replace an existing file (`clip 2.mp3`), and leave no partial file when they fail or are interrupted.

## Extract or convert audio

```
nokren audio [--format m4a|mp3|flac|wav|opus] [--quality KBPS] [--reencode] [--to DIR] FILE...
```

```bash
nokren audio --format mp3 --to ./out clip.mp4      # → ./out/clip.mp3
nokren audio --format m4a watamote-01.mp4          # copies the AAC stream, no quality loss
```

- Default format `m4a` (AAC), 192 kbps when encoding. `--quality` takes 48–320 kbps and is ignored for `flac` and `wav`.
- When the source codec already fits the target (AAC → m4a, MP3 → mp3, FLAC, PCM → wav, Opus), the stream is copied. `--reencode` forces encoding.
- A file without an audio stream fails with a message saying so.

## Convert video

```
nokren video [--format mp4|mkv|webm|mov] [--codec h264|hevc] [--quality high|balanced|compact]
             [--max-height N] [--copy] [--to DIR] FILE...
```

```bash
nokren video --format mov --codec hevc --max-height 240 --to ./out clip.mp4   # → ./out/clip.mov
nokren video --format mp4 --quality compact --max-height 720 screen-recording.mov
```

- Encodes with the Mac's hardware encoder (VideoToolbox). `webm` always uses VP9 (software, slower) and Opus audio.
- `--quality` sets the bitrate per pixel: `high`, `balanced` (default), `compact`.
- `--max-height N` scales down, never up.
- `--copy` copies the video stream instead of encoding when the codec fits the container and no `--max-height` is set. Much faster, no quality loss.

Exit code 1 if any file failed, with `error: <file>: <message>` on stderr (unreadable file, no audio stream, ffmpeg missing, ffmpeg failure).
