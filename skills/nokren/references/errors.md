# Errors, exit codes and retries

Every command prints result paths on stdout (one per line, or JSON with `--json` where supported) and messages on stderr: `error: <name>: <message>` for failures, `note: <name>: <message>` for caveats on a result that did succeed. A command runs its jobs to completion before it exits, so the exit code is the job status.

| Exit | Meaning |
|---|---|
| 0 | Every job succeeded (notes may still be printed) |
| 1 | At least one job failed; the others' paths are still on stdout. `link clean`: an input wasn't a web link. |
| 2 | Usage error: unknown option or value, nothing given, model not downloaded |
| 3 | `doc`: password needed or wrong |
| 4 | `doc read`: no such section, chunk or page |
| 130, 143 | Interrupted by SIGINT or SIGTERM; running jobs were cancelled (`download`, `convert`, `audio`, `video`, `transcribe`) |

## Handling a failure

1. Read the `error:` line: messages are written for people and usually name the fix.
2. Tool missing: `nokren tools` shows what was found. yt-dlp: `nokren tools install` (downloads it and verifies its SHA-256). ffmpeg: `brew install ffmpeg`. Ask before installing anything.
3. Input problems ("isn't an image Nokren can read", "has no audio stream", "isn't a readable PDF"): check the path exists and is the type you think; don't retry unchanged.
4. Network problems (download timed out, HTTP 429, HTTP 403): retry once after a pause. A retried download resumes from its staging folder. HTTP 403 that persists usually means yt-dlp needs updating: `nokren tools install`.
5. Batches: when one of several files fails, the paths on stdout are the ones that succeeded. Re-run only the failed inputs.

Never delete or overwrite files to "make room" for an output: Nokren already picks a free name (`name 2.ext`). Never retry a password-protected PDF with guessed passwords.

## Long operations

Downloads, video conversion, transcription and large PDFs can take minutes. Run them with a generous timeout, or in the background if your environment supports it, and check the output paths afterwards. With the Nokren MCP server connected, long operations are jobs you can poll and cancel instead: see [mcp.md](mcp.md). SIGINT or SIGTERM cancels the running jobs: their ffmpeg and yt-dlp processes are stopped, no partial file is left in the destination, and the command exits with 130 (SIGINT) or 143 (SIGTERM). SIGKILL can't be handled and may leave a hidden `.nokren-*` temp file behind; don't use it.
