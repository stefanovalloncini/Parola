#!/usr/bin/env python3
"""Fails when a text the app shows lacks a translation in the app's string catalog.

usage: check-strings.py <mac|ios> <DerivedData folder>

Reads the .stringsdata files the compiler writes for each source, so a Text("…") counts as much as a String(localized:).
The Shortcuts actions live in ParolaCore, which writes none; their literals are read from the source.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LANGUAGES = ("it", "es", "fr", "de")
APPS = {
    "mac": ("ParolaApp.build", ("ParolaApp/ParolaApp", "Shared"), "ParolaApp/ParolaApp/Resources/Localizable.xcstrings"),
    "ios": ("ParolaiOS.build", ("ParolaiOS/ParolaiOS", "Shared"), "ParolaiOS/ParolaiOS/Resources/Localizable.xcstrings"),
}
INTENT_TEXT = re.compile(
    r'(?:LocalizedStringResource = |IntentDescription\(\s*|title: |name: |description: |requestValueDialog: |dialog: |Summary\()'
    r'"((?:[^"\\]|\\.)*)"'
)


def compiled_texts(derived: Path, build: str, sources: tuple) -> dict:
    folders = [str(ROOT / source) + "/" for source in sources]
    newest = {}
    files = (derived / "Build/Intermediates.noindex" / build).rglob("*.stringsdata")
    # Each configuration keeps its own, so an old Release build's can still list texts the source has lost.
    for file in sorted(files, key=lambda file: file.stat().st_mtime):
        data = json.loads(file.read_text())
        source = data.get("source", "")
        if source.startswith(tuple(folders)) and Path(source).exists():
            newest[source] = data.get("tables", {}).get("Localizable", [])
    found = {}
    for source, entries in newest.items():
        for entry in entries:
            line = (entry.get("location") or {}).get("startingLine", 1)
            found.setdefault(entry["key"], f"{Path(source).relative_to(ROOT)}:{line}")
    return found


def intent_texts(app: str) -> dict:
    found = {}
    for file in sorted((ROOT / "ParolaCore/Sources/ParolaCore/Intents").glob("*.swift")):
        if app == "ios" and file.name == "DictationIntents.swift":
            continue
        for match in INTENT_TEXT.finditer(file.read_text()):
            key = re.sub(r"\\\(\\\.\$(\w+)\)", r"${\1}", match.group(1))
            if "\\(" not in key:
                found.setdefault(key, str(file.relative_to(ROOT)))
    return found


def untranslated(texts: dict, strings: dict) -> list:
    missing = []
    for key, place in texts.items():
        entry = strings.get(key, {})
        if entry.get("shouldTranslate") is False or not re.search(r"\w", re.sub(r"%(\d+\$)?(@|ll?[du]|[a-z])", "", key)):
            continue
        lacks = [language for language in LANGUAGES if language not in entry.get("localizations", {})]
        if lacks:
            missing.append(f"{place}: “{key}” has no {', '.join(lacks)}")
    return sorted(missing)


def main() -> int:
    if len(sys.argv) != 3 or sys.argv[1] not in APPS:
        print(__doc__, file=sys.stderr)
        return 2
    build, sources, catalog = APPS[sys.argv[1]]
    compiled = compiled_texts(Path(sys.argv[2]), build, sources)
    if not compiled:
        print(f"no .stringsdata of {sources[0]} in {sys.argv[2]}")
        return 1
    texts = {**intent_texts(sys.argv[1]), **compiled}
    missing = untranslated(texts, json.loads((ROOT / catalog).read_text())["strings"])
    print("\n".join(missing) if missing else f"{len(texts)} texts, all in {len(LANGUAGES)} languages besides English")
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
