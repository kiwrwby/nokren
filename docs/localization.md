# Localization

**english** / [русский](localization.ru.md) · [nokren](../README.md)

Nokren ships in 30 languages. English (the source) and Russian have had a human review. The other 28 translations are machine-checked drafts.

The translations are ru, uk, be, kk, uz (Latin), uz-Cyrl, de, fr, it, nl, es (Spain), es-419, pt-PT, pt-BR, pl, cs, sv, zh-Hans, zh-Hant, ja, ko, hi, bn, ur, id, vi, th, ar, tr.

## Resources

| What | File | Used by |
|---|---|---|
| App UI, notifications, alerts, NokrenCore errors and notes | `App/Resources/Localizable.xcstrings` | SwiftUI `Text`/`LocalizedStringKey`, `String(localized:)` |
| Shortcuts phrases and titles | `App/Resources/AppShortcuts.xcstrings` | App Intents |
| Share extension messages | `ShareExtension/Localizable.xcstrings` | `sync` routes `NokrenShare` keys to the extension's own bundle |
| Finder service titles | `App/Resources/<lang>.lproj/ServicesMenu.strings` | `NSServices` in `project.yml` |
| Browser extension | `Extension/_locales/<dir>/messages.json` | `browser.i18n.getMessage` (`t()` in `native.js`), `__MSG_extDescription__` in the manifest |

Foundation follows **System Settings → General → Language & Region → Applications**, with English as the fallback.

NokrenCore resolves `String(localized:)` against `Bundle.main`. Keep its errors and notes as `manual` entries in the app catalog. `Formatting.phase` looks up English progress names there too. The CLI and MCP helpers have no `.lproj` resources, so their messages, commands, tool names and structured fields stay in English.

The browser sets the popup language. Job phases, errors and notes come from the app and can appear in a different language.

Job options and models determine transcription and OCR languages independently of the interface.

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

Both browsers load all 30 `_locales` directories. Chrome picks one from its UI language, which follows the system list (es-MX gets `es_419`, zh-HK `zh_TW`); it has no UI in be, kk or uz, so those users get the next language Chrome has. Firefox negotiates against its build or language pack, maps es-MX to `es` (Spain), and never picks `uz_Cyrl`.

## Rules for strings

- English text doubles as the key. Editing it creates a new key that needs new translations.
- Use plural forms when the count is the only argument (`%lld files`). For multiple arguments, use a separate count label (`%@ · documents: %lld`).
- In Arabic and Urdu, wrap filenames, paths and commands in Unicode isolates (FSI U+2068 or LRI U+2066 through PDI U+2069). Without them, `--ocr` can display as `ocr--`. Use a left-to-right isolate for signed values such as `−95%`. Use ← or the self-mirroring › in settings paths. `check` rejects → and U+200E/U+200F marks in RTL strings.
- AppKit's standard menus (File, Edit, Window) come from macOS. In be, kk, uz, bn and ur macOS has no localization, so those menus stay English while the app's own items are translated.
- Destructive actions keep distinct labels from their cancel button in every language (`DISTINCT` in the tool).
- `WIDTHS` sets limits for Size, Speed, ETA and Saved at their default column widths and for the three mode segments in the 520 pt media sheet. `check` measures 13 pt system text with AppKit via `scripts/l10n/textwidth.swift`.
- Strings about deletion, privacy, permissions, model downloads or file handling match `SENSITIVE` and stay `needs_review` until a native speaker confirms them.

## Workflow

After editing a string, build the app and core library to extract the keys.

```bash
xcodegen generate --quiet
xcodebuild -project Nokren.xcodeproj -scheme Nokren -configuration Debug -derivedDataPath build/l10n build
swift build --target NokrenCore --scratch-path build/l10n-spm -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$PWD/build/l10n-core"
python3 scripts/l10n/catalog.py sync build/l10n build/l10n-core
```

Use a separate `--scratch-path`. An incremental build that skips compilation produces no `.stringsdata`. `sync` adds new keys, marks missing app keys `stale` and keeps NokrenCore entries `manual`. Remove obsolete manual keys by hand.

Export the rows for a language, edit the JSON and apply it.

```bash
python3 scripts/l10n/catalog.py todo de > de.json   # untranslated, stale-source and needs_review rows with the English
# fill in de.json: a string, {"plural": {...}}, optionally with "review": "why"
python3 scripts/l10n/catalog.py apply de de.json
```

Use `apply TAG FILE --reviewed` only for rows a fluent speaker has checked. It marks them `translated`.

Run both checks before committing.

```bash
python3 scripts/l10n/catalog.py check          # every language; exits non-zero on any problem
python3 scripts/l10n/catalog.py selftest       # the checker still catches injected defects
```

`check` validates coverage, placeholders, CLDR 48 plurals, ellipses, isolates, destructive labels, width budgets and browser `$n` substitutions. Review meaning and layout in the app.

## QA

Launch an isolated copy from the Debug build above. Pass the language in `QA_LANG`. Arguments after the app path are files to open.

```sh
app=build/l10n/Build/Products/Debug/Nokren.app
QA_LANG=de scripts/qa/isolated-app.sh "$app"
QA_LANG=ar QA_RTL=1 scripts/qa/isolated-app.sh "$app"
QA_PSEUDO=1 scripts/qa/isolated-app.sh "$app"
```

Check the table at its default width, Settings at minimum width, sheets, the inspector and the menu bar panel. Pseudolocalization doubles strings to expose clipping. For Arabic and Urdu, force RTL layout and check that Latin filenames stay intact and playback controls keep their direction.
