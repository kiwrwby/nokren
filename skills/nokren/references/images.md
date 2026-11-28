# Images: `nokren convert`

```
nokren convert [--format jpeg|png|webp|avif|heic|tiff|gif] [--quality 0-100] [--lossless]
               [--max-size PX] [--keep-metadata] [--to DIR] FILE...
```

Converts and compresses images on-device (ImageIO, libwebp for WebP). Reads anything ImageIO reads: HEIC, JPEG, PNG, TIFF, GIF, WebP, AVIF, RAW and more.

```bash
nokren convert --format webp --quality 80 --max-size 1024 --to ./out photo.heic
# stderr: photo.heic: 9,3 MB → 30 KB
# stdout: /path/out/photo.webp
nokren convert --format jpeg --quality 85 photos/*.heic   # next to each original
```

| Option | Default | Effect |
|---|---|---|
| `--format` | `webp` | `jpg` is accepted for `jpeg` |
| `--quality` | 82 | 0–100, lossy formats only |
| `--lossless` | off | WebP only |
| `--max-size PX` | none | Longest side in pixels; never upscales |
| `--keep-metadata` | off | Keep EXIF/GPS/IPTC. Off by default, which strips location and camera data; keep it only when the user wants it. |
| `--to DIR` | next to each file | Destination folder |

Behaviour:

- Originals are never modified. Existing files are never replaced: `photo 2.webp`.
- Orientation is applied, colour profiles (Display P3) are kept. JPEG has no alpha: transparency becomes white.
- Animated sources: only the first frame is converted; stderr says so in a `note:` line.
- Inside an agent sandbox that blocks IOSurface (Codex `workspace-write`), HEIC and AVIF can't be decoded or encoded: the job fails with `macOS couldn't decode the pixels…` or `Couldn't encode the image…` naming the sandbox. Run those conversions outside the sandbox.
- WebP output over 16,383 px on a side is refused; add `--max-size`.
- Files convert in parallel. Each result path is printed when done; any failure makes the exit code 1, with `error: <file>: <message>` on stderr.
