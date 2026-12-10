# Localization

The app ships English (development language) and 29 translations: ru, uk, be, kk, uz (Latin), uz-Cyrl, de, fr, it, nl, es (Spain), es-419, pt-PT, pt-BR, pl, cs, sv, zh-Hans, zh-Hant, ja, ko, hi, bn, ur, id, vi, th, ar, tr. Only English and Russian have had a human pass. Every other language is a draft: rows in `needs_review` are machine-checked (placeholders, plurals, ellipses, length of narrow labels) but no native speaker has read them.

## Resources

| What | File | Used by |
|---|---|---|
| App UI, notifications, alerts, NokrenCore errors and notes | `App/Resources/Localizable.xcstrings` | SwiftUI `Text`/`LocalizedStringKey`, `String(localized:)` |
| Shortcuts phrases and titles | `App/Resources/AppShortcuts.xcstrings` | App Intents |
| Share extension messages | `ShareExtension/Localizable.xcstrings` (compiled into the extension, which can't read the app's resources from its sandbox; `sync` routes the `NokrenShare` target's keys here) | `String(localized:)` |
| Finder service titles | `App/Resources/<lang>.lproj/ServicesMenu.strings` | `NSServices` in `project.yml` |
| Browser extension | `Extension/_locales/<dir>/messages.json` | `browser.i18n.getMessage` (`t()` in `native.js`), `__MSG_extDescription__` in the manifest |

No runtime translation, no custom lookup: Foundation picks the language from the app's per-app setting (System Settings › General › Language & Region › Applications) and falls back to English for anything missing.

NokrenCore is a package the app links. Its user-facing errors and notes use `String(localized:)`, which resolves against `Bundle.main`, so inside the app they come out in the app's language and their keys live in the app's catalog as `manual` entries. The command-line tool and the MCP server are in `Contents/Helpers`, have no `.lproj` of their own and stay English, as do CLI commands, MCP tool names and every machine-readable field. Progress phases are English names from NokrenCore that `Formatting.phase` looks up as catalog keys.

What the app sends to the browser extension (job phases, error messages, notes) is in the app's language; the extension's own labels follow the browser's language. With different languages in the app and the browser the popup mixes them; this is accepted.

UI language is independent of transcription and OCR language: those come from the job options and the model, never from the UI locale.

## Locale names

| Catalog | lproj | Extension `_locales` |
|---|---|---|
| es (Spain) | es | es |
| es-419 | es-419 | es_419 |
| pt-PT, pt-BR | pt-PT, pt-BR | pt_PT, pt_BR |
| uz (Latin) | uz | uz |
| uz-Cyrl | uz-Cyrl | uz_Cyrl |
| zh-Hans, zh-Hant | zh-Hans, zh-Hant | zh_CN, zh_TW |

`scripts/l10n/catalog.py` keeps the mapping in `LOCALES`. Region negotiation is Foundation's: es-MX and other Latin American regions get es-419, pt and pt-BR get pt-BR, pt-AO/pt-MZ get pt-PT, zh-HK/TW/MO get zh-Hant, zh-SG/CN get zh-Hans, uz-Latn-UZ gets uz, uz-Cyrl-UZ gets uz-Cyrl; a language that isn't shipped falls through to the next one in the user's list, then English.

## Browser extension languages

Measured on 2026-12-03 with a stub extension carrying all 30 `_locales` directories (Chrome for Testing 154 headless, Firefox 161 with its locale list overridden through Marionette): both load the extension with every directory, nothing is rejected.

- Chrome picks the directory from its own UI language, which on macOS follows the system language list. es-MX and other Latin American Spanish get `es_419`, pt gets `pt_BR`, zh-HK gets `zh_TW`. Chrome has no UI in be, kk or uz, so those users get the next language in their list that Chrome has (ru for a typical be/kk/uz list), else English.
- Firefox negotiates against its app locale, which comes from the build or an installed language pack. It does not map es-MX or es-AR to `es_419`; they get `es` (Spain). Firefox's Uzbek is Latin only, so `uz_Cyrl` is never chosen. be, kk, uz and ur work when the matching language pack is installed.
- Safari is not supported.

## Rules for strings

- English is the key. Changing the English text creates a new key; the old one goes stale and its translations stop shipping until the new key is translated.
- Counts use a plural variation (`%lld files`) only when the count is the only argument. With more arguments use a label form (`%@ · documents: %lld` in the translation) instead of nested plurals.
- File names, paths, commands and other technical tokens inside Arabic and Urdu text are wrapped in Unicode isolates (FSI U+2068 or LRI U+2066 … PDI U+2069), never in U+200E/U+200F marks; `check` rejects the marks, and a command-line flag (`--ocr`) left outside an isolate, which shows as `ocr--`. Text that mixes a sign or unit with a number in a view (`−95%`) gets a left-to-right isolate in code. Settings paths in Arabic and Urdu use ←: `→` doesn't mirror in right-to-left text (`›` does), and `check` rejects it there.
- AppKit's standard menus (File, Edit, Window) come from macOS. In be, kk, uz, bn and ur macOS has no localization, so those menus stay English while the app's own items are translated.
- Destructive actions keep distinct labels from their cancel button in every language (`DISTINCT` in the tool).
- Text with a fixed width has a budget in `WIDTHS`, in points of 13 pt system text: the table headers Size (`transfer.column.size`, apart from the "Size" of image and video dimensions), Speed, ETA and Saved at their default column width (61, 61, 45 and 47 pt; measured: 46 pt fits Saved, 49 pt is cut off), and the media sheet's three mode segments together (400 pt; 367 pt fits, 462 pt makes the form wider than the 520 pt sheet and clips it on both sides). `check` measures them with AppKit through `scripts/l10n/textwidth.swift`, so it needs `swift`.
- Strings about deletion, privacy, permissions, model downloads or file handling match `SENSITIVE` and stay `needs_review` until a native speaker confirms them.

## Workflow

Add or change a string in code, then extract keys. Xcode adds app keys to the catalog during an IDE build; from the command line run both builds and sync:

```bash
xcodegen generate --quiet
xcodebuild -project Nokren.xcodeproj -scheme Nokren -configuration Debug -derivedDataPath build/l10n build
swift build --target NokrenCore --scratch-path build/l10n-spm -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$PWD/build/l10n-core"
python3 scripts/l10n/catalog.py sync build/l10n build/l10n-core
```

The separate `--scratch-path` matters: an incremental `swift build` that compiles nothing also writes no `.stringsdata`, and `sync` would then see no NokrenCore keys. `sync` adds new keys, marks keys that vanished from the app as `stale` and keeps NokrenCore keys `manual`. Manual keys that are no longer used (a removed phase name, a removed core error) have to be deleted by hand.

Translate and review:

```bash
python3 scripts/l10n/catalog.py todo de > de.json   # untranslated, stale-source and needs_review rows with the English
# fill in de.json: a string, {"plural": {...}}, optionally with "review": "why"
python3 scripts/l10n/catalog.py apply de de.json
```

A native speaker's corrections go in the same way with `--reviewed`, which marks the rows `translated`. Use `--reviewed` only for text a fluent speaker has actually read.

Validate before committing:

```bash
python3 scripts/l10n/catalog.py check          # every language; exits non-zero on any problem
python3 scripts/l10n/catalog.py selftest       # the checker still catches injected defects
```

`check` covers coverage, placeholder sets and order-independent counts, plural categories (CLDR 48), ellipses, isolates, destructive labels, the `WIDTHS` budgets and the extension's `$n` substitutions. It does not judge meaning or length elsewhere; look at the language in the app (see QA below) after a large change.

## QA

Run a translated build only through `scripts/qa/isolated-app.sh`, which uses a separate bundle id and data folder. Launch it in a language with `-AppleLanguages '(de)'` on the command line. Check the transfer table at the default window size (narrow headers), Settings at its minimum width, sheets, the inspector and the menu bar panel; `QA_PSEUDO=1` doubles every string to find layouts that break before a language does; for Arabic and Urdu add `QA_RTL=1`, since a per-app language alone leaves the window left-to-right, and check that file names with Latin script stay in one piece and that playback-style controls are not mirrored.
