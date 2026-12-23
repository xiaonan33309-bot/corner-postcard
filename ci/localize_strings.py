"""Fill the app's string catalogs with the European translations in ci/localization/<language>.json.

usage: python3 ci/localize_strings.py          write missing or changed translations into App/*.xcstrings
       python3 ci/localize_strings.py --check  fail if a string lacks one of the languages, or the catalogs are out of date

Each JSON file maps the Simplified Chinese source key to its translation; a value with "one" and "other"
becomes a plural variation. A file with "base" (es-419 on es) only lists the strings that differ.
Translations for keys the catalog does not have yet (strings from an unmerged branch) are kept for later runs.
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FOLDER = ROOT / "ci/localization"
CATALOGS = {"strings": ROOT / "App/Localizable.xcstrings", "infoPlist": ROOT / "App/InfoPlist.xcstrings"}
# Languages translated elsewhere (by hand in Xcode); every key must have them too.
EXISTING = ["en", "ja", "ko", "zh-Hant"]


def tables():
    raw = {path.stem: json.loads(path.read_text()) for path in sorted(FOLDER.glob("*.json"))}
    result = {}
    for language, data in raw.items():
        merged = {"strings": {}, "infoPlist": {}}
        if "base" in data:
            for part in merged:
                merged[part].update(raw[data["base"]][part])
        for part in merged:
            merged[part].update(data.get(part, {}))
        result[language] = merged
    return result


def unit(value):
    if isinstance(value, dict):
        return {"variations": {"plural": {form: {"stringUnit": {"state": "translated", "value": text}}
                                          for form, text in value.items()}}}
    return {"stringUnit": {"state": "translated", "value": value}}


def main():
    check = "--check" in sys.argv
    translations = tables()
    missing = []
    for part, path in CATALOGS.items():
        catalog = json.loads(path.read_text())
        for key, entry in catalog["strings"].items():
            if entry.get("shouldTranslate") is False:
                continue
            localizations = entry.setdefault("localizations", {})
            for language, table in translations.items():
                if key in table[part]:
                    localizations[language] = unit(table[part][key])
                elif language not in localizations:
                    missing.append(f"{path.name}: {language}: {key!r}")
            for language in EXISTING:
                if language not in localizations:
                    missing.append(f"{path.name}: {language}: {key!r}")
            entry["localizations"] = dict(sorted(localizations.items()))
        original = path.read_text()
        if check:
            if catalog != json.loads(original):
                missing.append(f"{path.name}: translations not written yet, run without --check")
        else:
            path.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + ("\n" if original.endswith("\n") else ""))
    for line in missing:
        print("missing", line)
    if check and missing:
        sys.exit(1)
    print("Languages:", ", ".join(translations), "-", len(missing), "missing")


if __name__ == "__main__":
    main()
