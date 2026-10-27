#!/usr/bin/env bash
# Builds third-party rail blueprints (each with its author's signals) on lab
# surfaces of a new map, then runs tests/save-check over every surface.
# Usage: tests/bp_check.sh <blueprints.tsv> [render-dir]
#   blueprints.tsv: name<TAB>blueprint string, one per line (tests/bp_extract.py).
#   render-dir: also draw every planned blueprint (tests/render_scenes.py).
set -euo pipefail

LIST="${1:?usage: tests/bp_check.sh <blueprints.tsv> [render-dir]}"
RENDER="${2:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FACTORIO="${FACTORIO:-/mnt/Fast Files/SteamLibrary/steamapps/common/Factorio/bin/x64/factorio}"

TMP="$(mktemp -d /tmp/atm-bp.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/mods" "$TMP/write"
printf '[path]\nread-data=__PATH__executable__/../../data\nwrite-data=%s/write\n' "$TMP" > "$TMP/config.ini"
ln -s "$ROOT" "$TMP/mods/auto-train-manager"
ln -s "$ROOT/tests/save-check" "$TMP/mods/atm-save-check"
ln -s "$ROOT/tests/scenes" "$TMP/mods/atm-scenes"
cp -r "$ROOT/tests/bp-build" "$TMP/mods/atm-bp-build"
# The strings become Lua string literals; only base64 characters get through.
python3 -I - "$LIST" "$TMP/mods/atm-bp-build/bp_list.lua" <<'PY'
import re, sys
out = ["return {"]
for line in open(sys.argv[1]):
    name, _, s = line.rstrip("\n").partition("\t")
    if not re.fullmatch(r"0[A-Za-z0-9+/=]+", s):
        continue
    name = re.sub(r"[^A-Za-z0-9 _.,()+&'-]", "?", name)[:60]
    out.append('  { name = "%s", string = "%s" },' % (name.replace('"', ""), s))
out.append("}")
open(sys.argv[2], "w").write("\n".join(out) + "\n")
PY

cat > "$TMP/mods/mod-list.json" <<'JSON'
{"mods": [
  {"name": "base", "enabled": true},
  {"name": "elevated-rails", "enabled": true},
  {"name": "quality", "enabled": true},
  {"name": "space-age", "enabled": true},
  {"name": "auto-train-manager", "enabled": true},
  {"name": "atm-bp-build", "enabled": true}
]}
JSON
run() { "$FACTORIO" -c "$TMP/config.ini" --mod-directory "$TMP/mods" "$@"; }
run --create "$TMP/bp.zip" > "$TMP/create.log" 2>&1 || { tail -30 "$TMP/create.log"; exit 1; }
grep -E 'ATM-BP|Error' "$TMP/create.log" | sed 's/^.*ATM-BP /BP /' || true

# Check run: the save checker instead of the builder.
sed -i 's/"atm-bp-build"/"atm-save-check"/' "$TMP/mods/mod-list.json"
run --benchmark "$TMP/bp.zip" --benchmark-ticks 8 --disable-audio > "$TMP/check.log" 2>&1 || true
grep -E 'ATM-CHECK|Error' "$TMP/check.log" | sed 's/^ATM-CHECK //' | grep -v '^sample' || true

if [ -n "$RENDER" ]; then
  sed -i 's/"atm-save-check"/"atm-scenes"/' "$TMP/mods/mod-list.json"
  run --benchmark "$TMP/bp.zip" --benchmark-ticks 4 --disable-audio > "$TMP/scenes.log" 2>&1 || true
  mkdir -p "$RENDER"
  cp "$TMP"/write/script-output/atm-scenes/bp*.json "$RENDER/" 2>/dev/null || { echo "no scene dumps"; tail -20 "$TMP/scenes.log"; exit 1; }
  python3 -I "$ROOT/tests/render_scenes.py" "$RENDER"/bp*.json > /dev/null
fi

# Debugging: ATM_BP_PROBE=<mod folder> runs that mod (as "atm-scenes") on the map too.
if [ -n "${ATM_BP_PROBE:-}" ]; then
  rm -f "$TMP/mods/atm-scenes"; ln -s "$ATM_BP_PROBE" "$TMP/mods/atm-scenes"
  sed -i 's/"atm-save-check"/"atm-scenes"/' "$TMP/mods/mod-list.json"
  run --benchmark "$TMP/bp.zip" --benchmark-ticks 6 --disable-audio > "$TMP/probe.log" 2>&1 || true
  grep -E 'PROBE|Error' "$TMP/probe.log" | sed 's/^.*PROBE //' || true
fi
