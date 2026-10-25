#!/usr/bin/env bash
# Plans a save copy headlessly and writes the plan as JSON for tests/plot_dump.py.
# Usage: tests/plan_dump.sh <save.zip> <out.json>
# The save is copied; the user's mods are only symlinked (read-only).
# (Graphical runs are not used: the Steam build relaunches itself through
# Steam with the user's own data directory.)
set -euo pipefail

SAVE="${1:?usage: tests/plan_dump.sh <save.zip> <out.json>}"
OUT="${2:?usage: tests/plan_dump.sh <save.zip> <out.json>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FACTORIO="${FACTORIO:-/mnt/Fast Files/SteamLibrary/steamapps/common/Factorio/bin/x64/factorio}"
USER_MODS="${USER_MODS:-$HOME/.var/app/com.valvesoftware.Steam/.factorio/mods}"

TMP="$(mktemp -d /tmp/atm-plan-dump.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/mods" "$TMP/write"
printf '[path]\nread-data=__PATH__executable__/../../data\nwrite-data=%s/write\n' "$TMP" > "$TMP/config.ini"
cp "$SAVE" "$TMP/save.zip"
for zip in "$USER_MODS"/*.zip; do
  case "$(basename "$zip")" in auto-train-manager_*) continue ;; esac
  ln -s "$zip" "$TMP/mods/"
done
[ -f "$USER_MODS/mod-settings.dat" ] && cp "$USER_MODS/mod-settings.dat" "$TMP/mods/"
ln -s "$ROOT" "$TMP/mods/auto-train-manager"
ln -s "$ROOT/tests/plan-dump" "$TMP/mods/atm-plan-dump"
python3 -I - "$USER_MODS/mod-list.json" "$TMP/mods/mod-list.json" <<'PY'
import json, sys
mods = json.load(open(sys.argv[1]))["mods"]
mods = [m for m in mods if m["name"] not in ("auto-train-manager", "atm-plan-dump")]
mods += [{"name": "auto-train-manager", "enabled": True}, {"name": "atm-plan-dump", "enabled": True}]
json.dump({"mods": mods}, open(sys.argv[2], "w"), indent=1)
PY

"$FACTORIO" -c "$TMP/config.ini" --mod-directory "$TMP/mods" --benchmark "$TMP/save.zip" \
  --benchmark-ticks 2 --disable-audio > "$TMP/bench.log" 2>&1 || true

if ! grep -q 'ATM-DUMP DONE' "$TMP/bench.log"; then
  echo "plan dump did not finish; log tail:"; tail -40 "$TMP/bench.log"; exit 1
fi
grep 'ATM-DUMP DONE' "$TMP/bench.log"
cp "$TMP/write/script-output/atm-dump.json" "$OUT"
