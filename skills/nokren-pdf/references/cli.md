# `nokren doc` reference

All commands run on-device and make no network requests. Messages and progress go to stderr. With `--json`, stdout carries only JSON: one object per line, and one object per input file for `convert`.

## `nokren doc inspect [--password P] [--json] FILE`

Converts the PDF to the cached Agent-Ready package if needed, then reports on it.

| Field | Meaning |
|---|---|
| `source.name`, `source.pages`, `source.bytes`, `source.sha256` | The input PDF |
| `title`, `metadata` | PDF metadata: author, subject, creator, producer, keywords, created, modified |
| `textPages` | Pages read from the text layer |
| `ocrPages` | Pages read with OCR (scanned) |
| `emptyPages` | Pages with no readable text |
| `outlineEntries` | Number of bookmarks in the PDF |
| `sections`, `chunks` | How many the index has |
| `documentTokens` | Estimated tokens of the whole Markdown (±15%) |
| `warnings` | `[{page, message}]`; `page` is null for document-wide warnings |
| `package` | Path of the cached package. Valid while the cache keeps it: cleanup removes packages unused for a while or over the size limit. Run `inspect` again to get it back. |

## `nokren doc sections [--password P] [--json] FILE`

Without `--json` it prints one tab-separated line per chunk: id, pages, estimated tokens and heading path.

With `--json`:

- `sections`: one entry per heading, `{id, title, level, page, chunk, occurrence}`. `level` is 1 to 6.
- `chunks`: `{id, file, title, path, pages: [first, last], tokens, characters}`.

A chunk is a run of blocks under one top-level heading, split at block boundaries near 1,500 tokens. A chunk without a heading is titled by its opening words, in quotes.

## `nokren doc read (--chunk ID | --section ID | --pages N[-M]) [--password P] [--json] FILE`

- `--chunk c0007`: that chunk exactly.
- `--section s0012`: from that heading to the next heading of the same or a higher level. This can span several chunks.
- `--pages 40-42`: everything on those source pages.

Output is Markdown that starts with the page marker it begins on. With `--json` the result is `{source, selection, title, pages: [first, last], tokens, markdown}`.

Set `NOKREN_DEBUG=1` to see PDFKit's own log lines and crash messages on stderr. They are hidden by default.

## `nokren doc convert [--preset fast|balanced|agent] [--ocr] [--password P] [--to DIR] [--json] FILE...`

Writes the result next to each PDF, or into `--to`. Existing files are never overwritten: a second run gives `name 2.md`.

| Preset | Output | What it does |
|---|---|---|
| `fast` | `name.md` | Text layer only; scanned pages are listed as empty. Add `--ocr` to read them. |
| `balanced` (default) | `name.md` | Adds OCR, tables and bold section titles |
| `agent` | `name Markdown/` folder | The full package (see package-format.md) |

`--json` prints `{source, output, package, pages, tokens, chunks, ocrPages, warnings}` per file, or `{source, error}` for a file that failed.

## `nokren doc cache (status | clear) [--json]`

Reads or empties the cache folder; never converts. `--json` prints `{directory, packages, bytes, incomplete, limitBytes, maxAgeDays}`, and `clear` adds `removed`, `freedBytes` and `skippedInUse` (packages another Nokren process is reading right now are left in place).

## Markdown conventions

- Every page starts with `<!-- page N -->` (1-based, physical page order). Pages without text keep their marker.
- Headings are `#` to `######`. Lists use `- ` for bullets; numbered items keep their original numbers.
- Tables are Markdown tables. Cell text comes from the PDF's text layer, or from OCR on scanned pages.
- Links are `[text](url)` when the link's anchor text was found on the page. The rest are listed in `index.json` under `links`.
- Running headers, footers and page numbers are removed.
- `*` and `<` from the PDF are escaped, so document text never turns into markup.
