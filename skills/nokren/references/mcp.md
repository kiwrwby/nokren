# Nokren through MCP

When the client has the Nokren MCP server connected (tools named `nokren_*`, often shown as `mcp__nokren__…`), use those tools instead of the `nokren` CLI. They run the same operations, but long ones become jobs you can check and cancel, paths are confined to the server's roots, and nothing depends on a shell or its timeout. Use the CLI only for what the server doesn't expose: password-protected PDFs, `nokren tools install`, `doc cache`, the clipboard.

| Task | Tool | Key arguments |
|---|---|---|
| What's allowed and installed | `nokren_capabilities` | — |
| Clean links | `nokren_clean_link` | `urls` (1–100) |
| Download | `nokren_download_media` | `url`, `audio_only`, `audio_format`, `max_height` (one video per call) |
| Image | `nokren_convert_image` | `path`, `format`, `quality`, `max_size` |
| Audio / video | `nokren_convert_media` | `path`, `target` audio or video, `format`, `codec`, `max_height` |
| Transcript | `nokren_transcribe` | `path`, `model` (or `auto`), `language` (a code from `transcription_languages`), `formats`, `translate_to_english`, `vocabulary`, `identify_speakers` with optional `speaker_count` and `speaker_names` (the speaker model is a ~12 MB second download, see `speaker_model`), `allow_model_download` (ask first; only under the user's `ask` policy, capped by `model_download_limit_mb`; `offline` refuses it) |
| PDF to files | `nokren_convert_document` | `path`, `preset` |
| PDF overview and sections | `nokren_document_sections` | `path`, `offset`, `limit` |
| Read part of a PDF | `nokren_document_read` | `path` and one of `chunk`, `section`, `pages` |
| Job progress | `nokren_job_status` | `job_id`, `wait_seconds` |
| Read a job's text output | `nokren_read_output` | `job_id`, `file`, `offset`, `max_chars` |
| Stop a job | `nokren_cancel_job` | `job_id` |

## Paths

Every path must be inside one of the server's roots (`nokren_capabilities` lists them). Relative paths start at the first root. `output_dir` is created if missing; without it, results go next to the source (downloads: the first root). A path outside the roots, through a symlink that leaves them, or into `~/Library` and hidden home folders is refused: don't try to work around it, tell the user which folder the server would need.

## Jobs

Starting tools wait up to `wait_seconds` (default 10, max 30) and return the job's status. Short jobs come back `succeeded` with `outputs` right away. Otherwise:

1. Keep the `job_id`.
2. Call `nokren_job_status` with `job_id` and `wait_seconds: 30` until `state` is `succeeded`, `failed` or `cancelled`. It returns as soon as the job ends.
3. `succeeded`: the files in `outputs` exist; read `notes`. A transcription with `txt` among its formats also returns the first 4,000 characters of the transcript in `text`; when `text_truncated` is true, read the rest with `nokren_read_output` (`job_id`, `offset: text_next_offset`, up to 40,000 characters per call, continue with `next_offset`). The job list (`nokren_job_status` without `job_id`) carries no transcript text. `failed`: read `error` (and `log_tail`), fix the cause, start again; a failed download resumes from its staging folder. `cancelled`: no partial file was left.

Up to 16 jobs can be queued or running. Job ids last only while the server process runs: after a restart, `No job …` means check the output folder and start again.

## PDFs

`nokren_document_sections` returns `status: "preparing"` while a large PDF converts the first time: call it again with `wait_seconds: 30`. Then pick chunks by `title`, `path` and `pages`, and read them with `nokren_document_read`. A read over 20,000 tokens is refused with the chunk ids to read instead. Headings set in body type aren't detected as sections: when the topic isn't in `sections`, read the chunks whose pages are likely. Cite the `<!-- page N -->` markers. Rules for document content are in [documents.md](documents.md).

## Errors

Tool errors come back as text with `isError: true` and say what to change: an unknown argument, a value out of range, a missing file, a path outside the roots, a model that needs `allow_model_download`, a password-protected PDF. Follow the message; don't retry unchanged.
