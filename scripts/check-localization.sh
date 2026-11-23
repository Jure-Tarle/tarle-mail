#!/bin/bash
# Compare the strings the compiler extracts from the code with the string catalogs of both apps and the two iOS
# extensions. Fails when a user-visible key is missing from its catalog, has no complete German translation, uses
# different format specifiers in German, or is a count noun without plural variations.
#
# Usage: scripts/check-localization.sh [--no-build]
#   TM_LOC_DD   derived data folder (default .build/loc-dd); an existing SourcePackages folder inside it is reused offline
#   --no-build  skip the builds and read the .stringsdata files already in TM_LOC_DD
#   TM_LOC_VERBOSE=1  list every catalog key that no literal produces (default: the first eight)
set -euo pipefail
cd "$(dirname "$0")/.."

dd="${TM_LOC_DD:-.build/loc-dd}"
mkdir -p "$dd"

if [ "${1:-}" != "--no-build" ]; then
  resolve=()
  [ -d "$dd/SourcePackages" ] && resolve=(-disableAutomaticPackageResolution)
  [ -d TarleMail.xcodeproj ] || scripts/generate-project.sh >/dev/null
  # SWIFT_EMIT_LOC_STRINGS is forced for every target so the shared packages emit their strings as well.
  for target in "TarleMail-iOS|generic/platform=iOS Simulator" "TarleMail-macOS|platform=macOS"; do
    echo "==> build ${target%%|*} with string extraction"
    xcodebuild build -project TarleMail.xcodeproj -scheme "${target%%|*}" -destination "${target##*|}" \
      -derivedDataPath "$dd" ${resolve[@]+"${resolve[@]}"} CODE_SIGNING_ALLOWED=NO SWIFT_EMIT_LOC_STRINGS=YES \
      >"$dd/build-${target%%|*}.log" 2>&1 || { tail -30 "$dd/build-${target%%|*}.log"; echo "build failed"; exit 1; }
  done
fi

python3 -I - "$dd/Build/Intermediates.noindex" <<'PY'
import glob, json, os, re, sys
from collections import Counter

inter = sys.argv[1]
# (name, catalog, build folders whose .stringsdata belong to the catalog's bundle)
bundles = [
    ("iOS app", "apps/iOS/TarleMail/Support/Localizable.xcstrings",
     ["TarleMail.build/Debug-iphonesimulator/TarleMail-iOS.build", "TarleMailKit.build/Debug-iphonesimulator/*-t.build"]),
    ("iOS Notification Service", "apps/iOS/NotificationService/Localizable.xcstrings",
     ["TarleMail.build/Debug-iphonesimulator/TarleMail-iOS-NotificationService.build"]),
    ("iOS Share Extension", "apps/iOS/ShareExtension/Localizable.xcstrings",
     ["TarleMail.build/Debug-iphonesimulator/TarleMail-iOS-ShareExtension.build"]),
    ("macOS app", "apps/macOS/TarleMail/Resources/Localizable.xcstrings",
     ["TarleMail.build/Debug/TarleMail-macOS.build", "TarleMailKit.build/Debug/*-t.build"]),
]
SPEC = re.compile(r"%(?:\d+\$)?[-+ #0]*(?:\d+|\*)?(?:\.\d+)?(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGcCsSpaA]")
COUNT_NOUNS = ("items|messages|days|seconds|minutes|hours|accounts|times|contacts|pixels|actions|entries|characters|seats|"
               "attachments|files|folders|domains|users|members|devices|rules|filters|recipients|keys|attempts|Messages|Items")
COUNT_KEY = re.compile(r"%(?:\d+\$)?(?:lld|ld|d)\s+(?:\w+\s+){0,2}(?:" + COUNT_NOUNS + r")\b")
# Debug-only controls of the UI-test build; they are not shipped.
DEBUG_ONLY = {"Go Offline (Test)", "Go Online (Test)"}
# Counts that are never 1 (fixed picker choices, a constant limit, a server time to live of several minutes).
FIXED_COUNT = {
    "%lld seconds", "%lld messages per folder", "A note can have %lld characters at most.",
    "Send this link to %@. It works once and is valid for %lld minutes.",
}


def specs(text):
    return Counter(re.sub(r"%\d+\$", "%", s) for s in SPEC.findall(text.replace("%%", "")))


def visible(key):
    return bool(re.search(r"[^\W\d_]", SPEC.sub("", key.replace("%%", ""))))


def units(loc):
    """Every string unit of one localization: ('', unit) or ('plural.one', unit) and so on."""
    if "stringUnit" in loc:
        yield "", loc["stringUnit"]
    for kind, cases in loc.get("variations", {}).items():
        for case, sub in cases.items():
            for name, unit in units(sub):
                yield f"{kind}.{case}" + (f".{name}" if name else ""), unit


failures, warnings = [], []
for name, catalog_path, folders in bundles:
    catalog = json.load(open(catalog_path))["strings"]
    extracted = {}
    files = [f for pattern in folders for folder in glob.glob(os.path.join(inter, pattern))
             for f in glob.glob(folder + "/**/*.stringsdata", recursive=True)]
    if not files:
        failures.append(f"{name}: no .stringsdata found in {inter}; build without --no-build")
        continue
    for f in files:
        data = json.load(open(f))
        for table, entries in data.get("tables", {}).items():
            for entry in entries:
                if table != "Localizable":
                    warnings.append(f"{name}: table {table} is not covered by this check ({entry['key']!r})")
                    continue
                source = os.path.relpath(data["source"]) if data["source"].startswith("/") else data["source"]
                extracted.setdefault(entry["key"], f"{source}:{entry['location']['startingLine']}")
    problems = []
    for key, where in sorted(extracted.items()):
        if not visible(key) or key in DEBUG_ONLY:
            continue
        entry = catalog.get(key)
        if entry is None:
            problems.append(f"missing in catalog: {key!r} ({where})")
            continue
        de = entry.get("localizations", {}).get("de")
        if not de:
            problems.append(f"no de translation: {key!r} ({where})")
            continue
        found = list(units(de))
        if not found:
            problems.append(f"empty de translation: {key!r}")
        for case, unit in found:
            if unit.get("state") != "translated" or not unit.get("value", "").strip():
                problems.append(f"de {case or 'value'} not translated: {key!r}")
            elif not case and specs(unit["value"]) != specs(key):
                problems.append(f"de format specifiers differ: {key!r} -> {unit['value']!r}")
        has_plural = any(case.startswith("plural") for case, _ in found)
        single_count = len(re.findall(r"%(?:\d+\$)?(?:lld|ld|d)", key)) == 1
        if single_count and COUNT_KEY.search(key) and key not in FIXED_COUNT and not has_plural:
            problems.append(f"count noun without plural variations: {key!r} ({where})")
        elif has_plural:
            for lang in ("en", "de"):
                cases = {c.split(".")[1] for c, _ in units(entry.get("localizations", {}).get(lang, {})) if c.startswith("plural")}
                if not {"one", "other"} <= cases:
                    problems.append(f"plural variations of {lang} need one and other: {key!r}")
    stale = sorted(k for k in catalog if k not in extracted and visible(k))
    print(f"{name}: {len(extracted)} extracted keys, {len(catalog)} catalog keys, {len(problems)} problems, {len(stale)} not extracted")
    failures += [f"{name}: {p}" for p in problems]
    if stale:
        warnings.append(f"{name}: {len(stale)} catalog keys are not extracted from literals (dynamic lookups or unused): "
                        + "; ".join(repr(k) for k in stale[:(len(stale) if os.environ.get("TM_LOC_VERBOSE") else 8)]) + (" ..." if len(stale) > 8 and not os.environ.get("TM_LOC_VERBOSE") else ""))

# Permission prompts live in the built Info.plist and are localized by InfoPlist.xcstrings.
import plistlib
products = os.path.join(inter, "..", "..", "Products")
for name, plist, catalog_path in (
    ("iOS app", "Debug-iphonesimulator/TarleMail.app/Info.plist", "apps/iOS/TarleMail/Support/InfoPlist.xcstrings"),
    ("macOS app", "Debug/TarleMail.app/Contents/Info.plist", "apps/macOS/TarleMail/Resources/InfoPlist.xcstrings"),
):
    path = os.path.join(products, plist)
    if not os.path.exists(path):
        continue
    keys = [k for k in plistlib.load(open(path, "rb")) if k.endswith("UsageDescription")]
    catalog = json.load(open(catalog_path))["strings"] if os.path.exists(catalog_path) else {}
    for key in keys:
        if not any(unit.get("value") for _, unit in units(catalog.get(key, {}).get("localizations", {}).get("de", {}))):
            failures.append(f"{name}: {key} has no de translation in {catalog_path}")

for w in sorted(set(warnings)):
    print("warning:", w)
for p in failures:
    print("FAIL:", p)
print("localization check", "FAILED" if failures else "passed")
sys.exit(1 if failures else 0)
PY
