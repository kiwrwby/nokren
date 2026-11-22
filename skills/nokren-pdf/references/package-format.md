# Agent-Ready package

Created by `nokren doc convert --preset agent`. `inspect`, `sections` and `read` use the same package from the cache at `~/Library/Caches/Nokren/documents/<key>/`. The key is a hash of the PDF's bytes, the options and the engine version. The same inputs always produce byte-identical files; there are no timestamps.

```
name Markdown/
  document.md      the whole document, with <!-- page N --> markers
  index.json       navigation and provenance (schema nokren.document-index/1)
  manifest.json    what was produced from what (schema nokren.document-manifest/1)
  chunks/c0001.md  sections, each starting with <!-- chunk c0001 · pages 3–5 · Heading › Path -->
  assets/          figures: page-012-figure-01.jpg / .png, referenced from the Markdown
```

## index.json

| Field | Meaning |
|---|---|
| `source` | `{name, sha256, bytes, pages}` of the PDF |
| `title`, `metadata` | From the PDF |
| `documentTokens`, `tokenEstimate` | Estimated tokens of `document.md`, and the method used |
| `pages[]` | `{page, source: text\|ocr\|empty, chunk}`, one entry per PDF page |
| `outline[]` | PDF bookmarks: `{title, level, page}` |
| `sections[]` | `{id, title, level, page, chunk, occurrence}`, one per heading; `occurrence` counts repeats of the same heading line |
| `chunks[]` | `{id, file, title, path, pages: [first, last], tokens, characters}` |
| `assets[]` | Extracted figures: `{file, kind: raster\|vector, page, pages, width, height, bytes, sha256}`. One file per distinct image; repeated placements share it. A figure placed on more than a quarter of the pages (usually a logo or section tab) is referenced only on its first page; `pages` still lists every page. `document.md` refers to `assets/…`, chunks use `../assets/…`. Nothing describes what a figure shows — look at the file. |
| `links[]` | Links whose anchor text couldn't be placed inline: `{page, url, text}` |
| `warnings[]` | `{page, message}`: OCR pages, garbled text layers, detected tables, math, unreadable pages |

Ids (`c0001`, `s0001`) follow document order. They stay the same for the same PDF, options and engine version.

## manifest.json

`{engine, engineVersion, source, options, ocrPages, warningCount, outputs: [{path, bytes, sha256}]}`. Every file in the package except the manifest itself is listed with its hash, so a consumer can check the package is complete and unmodified.
