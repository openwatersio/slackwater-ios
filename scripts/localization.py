"""Compare a current-source Xcode export with the saved string catalog."""
import argparse
import json
from collections import Counter
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET


# CLDR's integer plural categories; ja, ko, and zh have only "other" and need no variants.
PLURAL_CATEGORIES = {
    **{language: {"one", "other"} for language in ("da", "de", "es", "fi", "fr", "it", "nb", "nl", "pt", "sv")},
    "ga": {"one", "two", "few", "many", "other"},
    "gd": {"one", "two", "few", "other"},
}


def string_units(value):
    if isinstance(value, dict):
        if not value:
            yield {}
        if "stringUnit" in value:
            yield value["stringUnit"]
        if "stringSet" in value:
            phrases = value["stringSet"]
            if not phrases.get("values"):
                yield {}
            for phrase in phrases.get("values", []):
                yield {"state": phrases.get("state"), "value": phrase}
        for key, child in value.items():
            if key not in ("stringUnit", "stringSet"):
                yield from string_units(child)


def placeholders(value):
    arguments = []
    index = 0
    for token in re.finditer(r"%(?:(\d+)\$)?[-+#0 ]*\d*(?:\.\d+)?(hh|ll|[hlLzjt])?([@diuoxXfFeEgGaAcCsSp%])", value):
        if token[3] == "%":
            continue
        index += 1
        arguments.append((int(token[1]) if token[1] else index, (token[2] or "") + token[3]))
    return Counter(arguments), Counter(re.findall(r"\$\{[^}]+\}", value))


def check(source, catalog, locales, source_language="en"):
    source = set(source)
    translatable = {key for key, entry in catalog.items() if entry.get("shouldTranslate") is not False}
    errors = [f"source: missing catalog key: {key}" for key in sorted(source - catalog.keys())]
    errors += [f"source: stale catalog key: {key}" for key in sorted(translatable - source)]
    for locale in locales:
        for key in sorted(translatable):
            units = list(string_units(catalog[key].get("localizations", {}).get(locale, {})))
            if not any(units):
                errors.append(f"{locale}: missing translation: {key}")
            elif any(unit.get("state") != "translated" or not unit.get("value") for unit in units):
                errors.append(f"{locale}: unfinished translation: {key}")
            else:
                original = catalog[key].get("localizations", {}).get(source_language, {})
                originals = list(string_units(original))
                if "plural" in original.get("variations", {}) and locale.split("-")[0] in PLURAL_CATEGORIES:
                    plural = catalog[key]["localizations"][locale].get("variations", {}).get("plural", {})
                    missing = PLURAL_CATEGORIES[locale.split("-")[0]] - plural.keys()
                    if missing:
                        errors.append(f"{locale}: missing plural categories: {key} ({', '.join(sorted(missing))})")
                expected = [placeholders(unit["value"]) for unit in originals if unit.get("value")] or [placeholders(key)]
                if any(placeholders(unit["value"]) not in expected for unit in units):
                    errors.append(f"{locale}: mismatched placeholders: {key}")
    return errors


def source_keys(export, catalog_path):
    ns = {"x": "urn:oasis:names:tc:xliff:document:1.2"}
    keys = set()
    found = False
    for xliff in export.rglob("*.xliff"):
        for file in ET.parse(xliff).findall("x:file", ns):
            if file.get("original") != catalog_path.as_posix():
                continue
            found = True
            for unit in file.findall(".//x:trans-unit", ns):
                keys.add(unit.attrib["id"].split("|==|", 1)[0])
    if not found or not keys:
        raise ValueError(f"No source keys exported for {catalog_path}")
    return keys


def project_inputs(entries):
    for entry in entries:
        path = entry.get("path")
        if not path:
            yield from project_inputs(entry.get("children", []))
        elif not path.startswith("<PRODUCTS>/"):
            yield path


def main(source_packages):
    paths = sorted(Path("Slackwater").glob("*.xcstrings"))
    catalogs = {path: json.loads(path.read_bytes()) for path in paths}
    project = json.loads(subprocess.check_output([
        "plutil", "-convert", "json", "-o", "-", "Slackwater.xcodeproj/project.xcproj",
    ]))
    source_language = project["localizations"]["development"]
    locales = [locale for locale in project["localizations"]["supported"]
               if locale not in ("Base", source_language)]
    if not locales:
        raise ValueError("No translation locales configured")
    Path("build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="localization-", dir="build") as directory:
        snapshot = Path(directory).resolve()
        for name in [*project_inputs(project["files"]), "Slackwater.xcodeproj", "TestPlans", "Slackwater.storekit"]:
            destination = snapshot / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            if name == "build/StillwellBundle.swift":
                # Include TestFlight strings without importing any staged model data.
                destination.write_text("import Foundation\nenum StillwellBundle { static let files: [String: Data] = [:] }\n")
            elif Path(name).is_dir():
                shutil.copytree(name, destination, dirs_exist_ok=True)
            else:
                shutil.copy2(name, destination)
        # Xcode exports stale translations unless its input catalogs start empty.
        for path, catalog in catalogs.items():
            (snapshot / path).write_text(json.dumps({**catalog, "strings": {}}))
        export = snapshot / "export"
        export.mkdir()
        log_path = snapshot / "localization-export.log"
        with log_path.open("w+") as log:
            result = subprocess.run([
                "xcodebuild", "-exportLocalizations", "-project", "Slackwater.xcodeproj",
                "-scheme", "Slackwater", "-derivedDataPath", str(snapshot / "DerivedData"),
                "-localizationPath", str(export), "-exportLanguage", source_language,
                "-clonedSourcePackagesDirPath", str(source_packages.resolve()),
                "STILLWELL_FLAG=STILLWELL_COMPARISON", "STILLWELL_EXCLUDE=",
                "SWIFT_EMIT_LOC_STRINGS=YES", "CODE_SIGNING_ALLOWED=NO",
            ], cwd=snapshot, stdout=log, stderr=subprocess.STDOUT)
            log.flush()
            log_path.replace("build/localization-export.log")
            if result.returncode:
                log.seek(0)
                print(log.read()[-12000:])
                return result.returncode
        sources = {path: source_keys(export, path) for path in paths}
    errors = []
    for path, catalog in catalogs.items():
        problems = check(sources[path], catalog["strings"], locales, catalog["sourceLanguage"])
        errors.extend(problems)
        for problem in problems:
            print(f"{path}: {problem}")
        print(f"{path}: {len(sources[path])} source keys, locales {', '.join(locales)}, {len(problems)} errors")
    return bool(errors)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-packages", type=Path, default=Path("build/SourcePackages"))
    raise SystemExit(main(parser.parse_args().source_packages))
