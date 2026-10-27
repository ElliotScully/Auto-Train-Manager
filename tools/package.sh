#!/usr/bin/env bash
# Builds the mod portal zip: dist/<name>_<version>.zip holding one
# <name>/ folder with only the files the game needs (no tests or docs).
# Usage: tools/package.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
read -r NAME VERSION < <(python3 -I -c 'import json; i = json.load(open("info.json")); print(i["name"], i["version"])')
FILES=(info.json changelog.txt thumbnail.png LICENSE README.md data.lua settings.lua control.lua locale scripts graphics)

OUT="$ROOT/dist/${NAME}_${VERSION}.zip"
mkdir -p "$ROOT/dist"
rm -f "$OUT"
python3 -I - "$OUT" "$NAME" "${FILES[@]}" <<'PY'
import os, sys, zipfile
out, name, files = sys.argv[1], sys.argv[2], sys.argv[3:]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for f in files:
        paths = [f] if os.path.isfile(f) else sorted(
            os.path.join(d, n) for d, _, ns in os.walk(f) for n in ns)
        for p in paths:
            z.write(p, f"{name}/{p}")
PY
echo "$OUT ($(du -h "$OUT" | cut -f1))"
