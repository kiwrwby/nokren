#!/usr/bin/env python3
"""Nokren localization resources: the String Catalogs, Finder service titles and the browser extension's messages.

  scripts/l10n/catalog.py sync APP CORE          add keys from the compiler .stringsdata of the app (APP) and NokrenCore (CORE),
                                                 mark vanished keys stale (see docs/localization.md for both builds)
  scripts/l10n/catalog.py todo TAG               print untranslated, stale-source and needs-review rows as an overlay to fill in
  scripts/l10n/catalog.py apply TAG FILE [--reviewed]
                                                 merge an overlay into every resource; --reviewed marks the rows translated
  scripts/l10n/catalog.py check [TAG...]         coverage, placeholders, ellipses, CLDR plural categories, destructive labels,
                                                 widths of fixed-width labels (needs swift)
  scripts/l10n/catalog.py selftest               injects defects into copies and expects check to report each one

An overlay is JSON: {"Localizable": {key: value}, "AppShortcuts": {...}, "ShareExtension": {...}, "ServicesMenu": {...},
"Extension": {name: value}}. ShareExtension is the Share extension's own catalog (ShareExtension/Localizable.xcstrings):
it is compiled into the extension, which can't read the app's resources from its sandbox.
A value is a string, {"plural": {CLDR category: string}} or either form with "review": "why", which keeps the row in
needs_review. Rows whose English mentions deletion, privacy, permissions, model downloads or file handling stay
needs_review until applied with --reviewed, which is how a native speaker's corrections land. English is the key, so a
changed English string is a new key: the old one turns stale on sync and its translations no longer ship.
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / "App/Resources"
EXTENSION = ROOT / "Extension/_locales"

# Catalog language -> extension _locales directory. es is Spain, uz is Latin script (Xcode compiles uz-Latn to uz.lproj).
LOCALES = {
    "en": "en", "ru": "ru", "uk": "uk", "be": "be", "kk": "kk", "uz": "uz", "uz-Cyrl": "uz_Cyrl",
    "de": "de", "fr": "fr", "it": "it", "nl": "nl", "es": "es", "es-419": "es_419", "pt-PT": "pt_PT", "pt-BR": "pt_BR",
    "pl": "pl", "cs": "cs", "sv": "sv", "zh-Hans": "zh_CN", "zh-Hant": "zh_TW", "ja": "ja", "ko": "ko",
    "hi": "hi", "bn": "bn", "ur": "ur", "id": "id", "vi": "vi", "th": "th", "ar": "ar", "tr": "tr",
}
RTL = {"ar", "ur"}
# A command-line flag outside an isolate: in right-to-left text its leading "-" shows at the wrong end ("ocr--").
BARE_FLAG = re.compile(r"(?<![\w\u2066\u2068-])--?[A-Za-z]")
ISOLATED = re.compile(r"[\u2066\u2067\u2068][^\u2069]*\u2069")
# CLDR 48 cardinal categories.
PLURALS = {
    "ru": "one few many other", "uk": "one few many other", "be": "one few many other", "pl": "one few many other",
    "cs": "one few many other", "ar": "zero one two few many other", "fr": "one many other", "it": "one many other",
    "es": "one many other", "pt": "one many other", "zh": "other", "ja": "other", "ko": "other", "th": "other",
    "id": "other", "vi": "other",
}
SENSITIVE = re.compile(r"\bdelet|\bremov|\bclear\b|\bstop|\boverwrit|\bfrees\b|\bprivacy|\btracking|\bnetwork|\boffline|"
                       r"\bonline|\bon this mac\b|\blisten|\bsign-in|\bsign in\b|\bpassword|\ballow|\bpermission|system settings|"
                       r"\bregister|\bmodels?\b.*\bdownload|\bdownload.*\bmodels?\b|hugging ?face|\boriginals?\b|"
                       r"\bon disk\b|\bmoved\b|\bcache\b|\bmissing\b|\bsandbox|\bcancel", re.I)
# Labels that share a surface or contrast halting with destroying must differ. Remove may equal Delete only while
# "Remove from List" (which keeps the files) still differs from it; Cancel and Stop abort on different surfaces.
DISTINCT = ["Cancel", "Stop", "Remove", "Delete", "Remove from List"]
SHARED = {frozenset({"Remove", "Remove from List"}), frozenset({"Cancel", "Stop"})}
PLACEHOLDER = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|u|lu|llu|@|lf|f|\.\d+f)|\$\{\w+\}")
INTEGER = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|u|lu|llu)")
SUBSTITUTION = re.compile(r"\$(\d)")
# Text that has to fit a fixed width, in points of 13 pt system text (measured in the app; past the limit it clips).
# Table headers at their default column width: 46 pt fits Saved, 49 pt is cut off. The media sheet's mode segments
# together: 367 pt fits the 520 pt sheet, 462 pt makes the form wider than the sheet and clips it on both sides.
WIDTHS = {("transfer.column.size",): 61, ("Speed",): 61, ("ETA",): 45, ("Saved",): 47, ("Extract Audio", "Convert Video", "Transcribe"): 400}
measured = {}


def widths(texts):
    """Points per text, from AppKit; one swift run for everything not measured yet."""
    missing = sorted(set(texts) - set(measured))
    if missing:
        output = subprocess.run(["swift", str(ROOT / "scripts/l10n/textwidth.swift")], input=json.dumps(missing).encode(),
                                capture_output=True, check=True).stdout
        measured.update(zip(missing, json.loads(output)))
    return [measured[t] for t in texts]


def categories(tag):
    return set((PLURALS.get(tag) or PLURALS.get(tag.split("-")[0]) or "one other").split())


def kinds(text):
    return sorted(re.sub(r"\d+\$", "", p) for p in PLACEHOLDER.findall(text.replace("%%", "")))


def argument_kinds(text):
    """{argument number: kind} of a format string, numbered as `%2$@` says or else by position."""
    found = re.findall(r"%(?:(\d+)\$)?(lld|ld|d|u|lu|llu|@|lf|f|\.\d+f)", text.replace("%%", ""))
    return {int(index) if index else position: kind for position, (index, kind) in enumerate(found, 1)}


CATALOGS = ("Localizable", "AppShortcuts", "ShareExtension")


def catalog_path(table):
    return ROOT / "ShareExtension/Localizable.xcstrings" if table == "ShareExtension" else RESOURCES / f"{table}.xcstrings"


def load(table):
    return json.loads(catalog_path(table).read_text())


def save(table, catalog):
    # Xcode's own serialization, so opening the catalog in Xcode doesn't rewrite it.
    catalog_path(table).write_text(json.dumps(catalog, indent=2, separators=(",", " : "), ensure_ascii=False, sort_keys=True))


def services_keys():
    """Finder service titles, in project.yml order."""
    text = (ROOT / "project.yml").read_text()
    return re.findall(r"NSMenuItem:\s*\n\s*default: (.+)", text)


def read_strings(path):
    if not path.exists():
        return {}
    return {k: v.replace('\\"', '"') for k, v in re.findall(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', path.read_text(), re.M)}


def write_strings(path, entries):
    path.parent.mkdir(exist_ok=True)
    escape = lambda s: s.replace('"', '\\"')
    lines = ["/* Finder Quick Actions (NSServices in project.yml). */"]
    lines += [f'"{escape(k)}" = "{escape(entries[k])}";' for k in services_keys() if k in entries]
    path.write_text("\n".join(lines) + "\n")


def extension_source():
    return json.loads((EXTENSION / "en/messages.json").read_text())


def translatable(entry):
    return entry.get("shouldTranslate", True) and entry.get("extractionState") != "stale"


def unit_forms(localization):
    """(state, {category or "": text}) of one catalog localization, or None."""
    if "stringUnit" in localization:
        return localization["stringUnit"]["state"], {"": localization["stringUnit"]["value"]}
    if "stringSet" in localization:
        return localization["stringSet"]["state"], {str(i): v for i, v in enumerate(localization["stringSet"]["values"])}
    plural = localization.get("variations", {}).get("plural")
    if plural:
        states = {v["stringUnit"]["state"] for v in plural.values()}
        state = "needs_review" if "needs_review" in states else states.pop()
        return state, {k: v["stringUnit"]["value"] for k, v in plural.items()}
    return None


# MARK: rows


def rows(tag):
    """Every translatable row as (table, key, English, {form: text} or None, state)."""
    out = []
    for table in CATALOGS:
        for key, entry in load(table)["strings"].items():
            if not key or not translatable(entry):
                continue
            english = entry.get("localizations", {}).get("en")
            source = unit_forms(english)[1] if english else {"": key}
            found = entry.get("localizations", {}).get(tag)
            state, forms = unit_forms(found) if found else ("translated", source) if tag == "en" else (None, None)
            out.append((table, key, source, forms, state))
    services = read_strings(RESOURCES / f"{tag}.lproj/ServicesMenu.strings")
    for key in services_keys():
        value = key if tag == "en" else services.get(key)
        out.append(("ServicesMenu", key, {"": key}, {"": value} if value else None, "translated" if value else None))
    messages = json.loads((EXTENSION / LOCALES[tag] / "messages.json").read_text()) if (EXTENSION / LOCALES[tag] / "messages.json").exists() else {}
    for name, message in extension_source().items():
        value = messages.get(name, {}).get("message")
        out.append(("Extension", name, {"": message["message"]}, {"": value} if value else None, "translated" if value else None))
    return out


def problems_for(tag):
    problems, shown, fitted = [], {}, {}
    for table, key, source, forms, state in rows(tag):
        where = f"{tag} {table} {key[:60]!r}"
        english = next(iter(source.values()))
        if forms is None:
            problems.append(f"{where}: not translated"); continue
        if set(forms) - {""} and table != "AppShortcuts":
            if not INTEGER.search(english) or len(PLACEHOLDER.findall(english)) != 1:
                problems.append(f"{where}: plural forms need exactly one integer placeholder")
            if set(forms) != categories(tag) and not (tag == "en" and set(forms) >= {"one", "other"}):
                problems.append(f"{where}: plural categories {sorted(forms)} != CLDR {sorted(categories(tag))}")
        for category, text in forms.items():
            if not text.strip():
                problems.append(f"{where}: empty"); continue
            if table == "Extension":
                if sorted(set(SUBSTITUTION.findall(text))) != sorted(set(SUBSTITUTION.findall(english))):
                    problems.append(f"{where}: substitutions {text!r}")
            else:
                got, expected = kinds(text), kinds(english)
                spelled = category in ("zero", "one", "two") and sorted(p for p in expected if p not in got) == kinds(" ".join(INTEGER.findall(english)))
                if got != expected and not spelled:
                    problems.append(f"{where}: placeholders {got} != {expected} in {text!r}")
                positional = re.findall(r"%(\d+)\$", text)
                if positional and len(positional) != len(PLACEHOLDER.findall(text.replace("%%", ""))):
                    problems.append(f"{where}: mixes positional and sequential placeholders")
                # %2$@ takes the second argument, which must be the same kind as English's second placeholder:
                # a String bound to %lld crashes or prints garbage, and the sorted kinds above can't see it.
                order = argument_kinds(english)
                for index, kind in argument_kinds(text).items():
                    if index not in order:
                        problems.append(f"{where}: %{index}$ points past English's {len(order)} placeholders")
                    elif order[index] != kind:
                        problems.append(f"{where}: %{index}${kind} is %{order[index]} in English")
            if english.endswith("…") != text.endswith(("…", "⋯")):
                problems.append(f"{where}: ellipsis differs from English")
            if "\u200e" in text or "\u200f" in text:
                problems.append(f"{where}: directional mark; isolate the placeholder with U+2068 … U+2069 instead")
            if tag in RTL and "→" in text:
                problems.append(f"{where}: → doesn't mirror in right-to-left text; use ← (› and > mirror on their own)")
            if tag in RTL and BARE_FLAG.search(ISOLATED.sub("", text)):
                problems.append(f"{where}: command-line flag outside an isolate; wrap it (or the whole command) in U+2066 … U+2069")
        if table == "Localizable" and "" in forms and any(key in keys for keys in WIDTHS):
            fitted[key] = forms[""]
        if table == "Localizable" and key in DISTINCT and "" in forms:
            shown[key] = re.sub(r"[\s_…⋯]", "", forms[""]).casefold()
    for i, a in enumerate(DISTINCT):
        for b in DISTINCT[i + 1:]:
            if a in shown and shown.get(a) == shown.get(b) and frozenset({a, b}) not in SHARED:
                if {a, b} == {"Remove", "Delete"} and shown.get("Remove from List") != shown.get("Delete"):
                    continue
                problems.append(f"{tag}: destructive labels {a!r} and {b!r} are the same text")
    for keys, limit in WIDTHS.items():
        if all(k in fitted for k in keys) and (width := sum(widths([fitted[k] for k in keys]))) > limit:
            problems.append(f"{tag}: {' + '.join(keys)} take {width} pt, over the {limit} pt they have")
    return problems


# MARK: commands


def sync(app, core):
    """Xcode adds extracted keys to the catalog during an IDE build, xcodebuild doesn't; this does the same from .stringsdata.
    NokrenCore is a package the app links, so its keys are extracted separately and kept as manual entries."""
    core_files = {p.stem for p in (ROOT / "Sources/NokrenCore").rglob("*.swift")}
    found, manual = {}, set()
    for directory, is_core in ((app, False), (core, True)):
        for path in Path(directory).rglob("*.stringsdata"):
            if is_core and path.stem not in core_files:
                continue  # dependencies (WhisperKit) are compiled into the same folder
            for table, entries in json.loads(path.read_text()).get("tables", {}).items():
                # The Share extension is built into the same folder; its strings go to its own catalog.
                if table == "Localizable" and "NokrenShare.build" in path.parts:
                    table = "ShareExtension"
                for entry in entries:
                    found.setdefault(table, {})[entry["key"]] = entry.get("comment") or None
                    if is_core:
                        manual.add((table, entry["key"]))
    for table in CATALOGS:
        catalog = load(table)
        strings, keys = catalog["strings"], found.get(table, {})
        added = [k for k in keys if k not in strings]
        for key in added:
            strings[key] = {"comment": keys[key]} if keys[key] else {}
        stale = []
        for key, entry in strings.items():
            if (table, key) in manual:
                entry["extractionState"] = "manual"
            elif key and key not in keys and entry.get("extractionState") not in ("stale", "manual"):
                # Manual keys are also looked up by value (progress phases in Formatting.phase); remove those by hand.
                entry["extractionState"] = "stale"; stale.append(key)
            elif key in keys and entry.get("extractionState") == "stale":
                del entry["extractionState"]
        save(table, catalog)
        print(f"{table}: {len(added)} added, {len(stale)} marked stale")


def todo(tag):
    overlay = {}
    for table, key, source, forms, state in rows(tag):
        if forms is None or state == "needs_review":
            english = next(iter(source.values()))
            overlay.setdefault(table, {})[key] = {"english": english, "current": forms, "state": state or "missing"}
    print(json.dumps(overlay, indent=1, ensure_ascii=False))


def apply(tag, overlay_path, reviewed=False):
    overlay = json.loads(Path(overlay_path).read_text())
    for table in CATALOGS:
        if table not in overlay:
            continue
        catalog = load(table)
        for key, value in overlay[table].items():
            entry = catalog["strings"].get(key)
            if entry is None:
                raise SystemExit(f"{table}: no key {key!r}; run sync first")
            value = value if isinstance(value, dict) and ({"value", "plural"} & set(value)) else {("plural" if isinstance(value, dict) else "value"): value}
            review = not reviewed and bool(value.get("review") or SENSITIVE.search(key))
            state = "needs_review" if review else "translated"
            if "plural" in value:
                localization = {"variations": {"plural": {c: {"stringUnit": {"state": state, "value": v}} for c, v in value["plural"].items()}}}
            else:
                localization = {"stringUnit": {"state": state, "value": value["value"]}}
            entry.setdefault("localizations", {})[tag] = localization
        save(table, catalog)
    if "ServicesMenu" in overlay:
        path = RESOURCES / f"{tag}.lproj/ServicesMenu.strings"
        entries = read_strings(path)
        entries.update({k: (v["value"] if isinstance(v, dict) else v) for k, v in overlay["ServicesMenu"].items()})
        write_strings(path, entries)
    if "Extension" in overlay:
        path = EXTENSION / LOCALES[tag] / "messages.json"
        messages = json.loads(path.read_text()) if path.exists() else {}
        source = extension_source()
        for name, value in overlay["Extension"].items():
            if name not in source:
                raise SystemExit(f"Extension: no message {name!r}")
            messages[name] = {"message": value["value"] if isinstance(value, dict) else value}
        path.parent.mkdir(exist_ok=True)
        ordered = {name: messages[name] for name in source if name in messages}
        path.write_text(json.dumps(ordered, indent=2, ensure_ascii=False) + "\n")
    print(f"{tag}: applied {sum(len(v) for v in overlay.values())} rows")


def check(tags):
    failures = 0
    texts = [f[""] for t in tags or list(LOCALES) for table, key, _, f, _ in rows(t) if f and "" in f and any(key in k for k in WIDTHS)]
    widths(texts)
    for tag in tags or list(LOCALES):
        problems = problems_for(tag)
        all_rows = rows(tag)
        review = sum(state == "needs_review" for *_, state in all_rows)
        failures += bool(problems)
        print(f"{tag}: {'PASS' if not problems else f'{len(problems)} problems'} ({len(all_rows)} rows, {review} needs review)")
        for problem in problems[:30]:
            print("  " + problem)
    stale = [k for t in CATALOGS for k, e in load(t)["strings"].items() if e.get("extractionState") == "stale"]
    if stale:
        print(f"stale keys (not in the source any more, still in the catalog): {len(stale)}, first {stale[0]!r}")
    return failures


def selftest():
    global RESOURCES, EXTENSION
    original = (RESOURCES, EXTENSION)
    with tempfile.TemporaryDirectory() as temporary:
        RESOURCES = Path(temporary) / "Resources"
        EXTENSION = Path(temporary) / "_locales"
        shutil.copytree(original[0], RESOURCES)
        shutil.copytree(original[1], EXTENSION)
        try:
            tag = "ru"
            assert not problems_for(tag), "selftest needs a passing ru"
            catalog = load("Localizable")
            strings = catalog["strings"]
            with_placeholder = next(k for k, e in strings.items() if "%@" in k and "stringUnit" in e.get("localizations", {}).get(tag, {}))
            strings[with_placeholder]["localizations"][tag]["stringUnit"]["value"] = "x"
            with_ellipsis = next(k for k, e in strings.items() if k.endswith("…") and "stringUnit" in e.get("localizations", {}).get(tag, {}))
            strings[with_ellipsis]["localizations"][tag]["stringUnit"]["value"] = "x"
            strings["Stop"]["localizations"][tag] = strings["Remove from List"]["localizations"][tag]
            mixed = next(k for k, e in strings.items() if re.fullmatch(r"[^%]*%@[^%]*%lld[^%]*", k) and "stringUnit" in e.get("localizations", {}).get(tag, {})
                         and k not in (with_placeholder, with_ellipsis))
            strings[mixed]["localizations"][tag]["stringUnit"]["value"] = "%2$@ %1$lld"
            plural = next(k for k, e in strings.items() if "variations" in e.get("localizations", {}).get(tag, {}))
            del strings[plural]["localizations"][tag]["variations"]["plural"]["few"]
            untranslated = next(k for k, e in strings.items() if k and translatable(e) and tag in e.get("localizations", {}) and k not in (with_placeholder, with_ellipsis, plural, "Stop"))
            del strings[untranslated]["localizations"][tag]
            save("Localizable", catalog)
            messages = json.loads((EXTENSION / "ru/messages.json").read_text())
            messages["copiedValue"]["message"] = "Скопировано"
            (EXTENSION / "ru/messages.json").write_text(json.dumps(messages, ensure_ascii=False))
            report = "\n".join(problems_for(tag))
            for expected in ("placeholders", "ellipsis", "destructive labels", "plural categories", "not translated", "substitutions", "is %lld in English"):
                assert expected in report, f"check missed {expected}"
            assert not problems_for("ar"), "selftest needs a passing ar"
            catalog = load("Localizable")
            arabic = [k for k, e in catalog["strings"].items() if "stringUnit" in e.get("localizations", {}).get("ar", {})][:3]
            catalog["strings"][arabic[0]]["localizations"]["ar"]["stringUnit"]["value"] += " \u200f"
            catalog["strings"][arabic[1]]["localizations"]["ar"]["stringUnit"]["value"] += " →"
            catalog["strings"][arabic[2]]["localizations"]["ar"]["stringUnit"]["value"] += " --ocr"
            catalog["strings"]["Saved"]["localizations"]["ar"]["stringUnit"]["value"] = "تم التوفير في المجموع"
            save("Localizable", catalog)
            report = "\n".join(problems_for("ar"))
            for expected in ("directional mark", "doesn't mirror", "flag outside an isolate", "over the 47 pt"):
                assert expected in report, f"check missed {expected}"
        finally:
            RESOURCES, EXTENSION = original
    print("selftest: placeholder, positional type, ellipsis, destructive label, plural, coverage, extension, directional mark, RTL arrow, bare RTL flag and width defects reported")


if __name__ == "__main__":
    command, arguments = sys.argv[1], sys.argv[2:]
    if command == "sync":
        sync(arguments[0], arguments[1])
    elif command == "todo":
        todo(arguments[0])
    elif command == "apply":
        apply(arguments[0], arguments[1], reviewed="--reviewed" in arguments)
    elif command == "check":
        sys.exit(1 if check(arguments) else 0)
    elif command == "selftest":
        selftest()
    else:
        raise SystemExit(__doc__)
