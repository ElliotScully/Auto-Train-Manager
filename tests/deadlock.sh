#!/usr/bin/env bash
# Runs a save copy's trains headlessly for a while after re-signalling every
# rail network instantly, and reports trains stuck at a signal for a minute.
# Usage: tests/deadlock.sh <save.zip> [ticks=108000] [keep]
#   keep: do not re-signal (baseline with the save's own signals).
# The save is copied; the user's mods are only symlinked (read-only).
set -euo pipefail

SAVE="${1:?usage: tests/deadlock.sh <save.zip> [ticks] [keep]}"
TICKS="${2:-108000}"
MODE="${3:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FACTORIO="${FACTORIO:-/mnt/Fast Files/SteamLibrary/steamapps/common/Factorio/bin/x64/factorio}"
USER_MODS="${USER_MODS:-$HOME/.var/app/com.valvesoftware.Steam/.factorio/mods}"

TMP="$(mktemp -d /tmp/atm-deadlock.XXXXXX)"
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
ln -s "$ROOT/tests/deadlock" "$TMP/mods/atm-deadlock"
EXTRA=""
if [ "$MODE" = "keep" ]; then
  # An empty marker mod tells the checker to keep the save's own signals.
  mkdir -p "$TMP/mods/atm-deadlock-keep"
  printf '{"name":"atm-deadlock-keep","version":"0.0.1","title":"keep","author":"t","factorio_version":"2.1"}' > "$TMP/mods/atm-deadlock-keep/info.json"
  EXTRA="atm-deadlock-keep"
fi
python3 -I - "$USER_MODS/mod-list.json" "$TMP/mods/mod-list.json" "$EXTRA" <<'PY'
import json, sys
mods = json.load(open(sys.argv[1]))["mods"]
ours = ["auto-train-manager", "atm-deadlock"] + ([sys.argv[3]] if sys.argv[3] else [])
mods = [m for m in mods if m["name"] not in ours] + [{"name": n, "enabled": True} for n in ours]
json.dump({"mods": mods}, open(sys.argv[2], "w"), indent=1)
PY

"$FACTORIO" -c "$TMP/config.ini" --mod-directory "$TMP/mods" --benchmark "$TMP/save.zip" \
  --benchmark-ticks "$TICKS" --disable-audio > "$TMP/bench.log" 2>&1 || true
grep -E 'ATM-DL|Error|error' "$TMP/bench.log" | sed 's/^ATM-DL //' || true
if grep -q 'Error' "$TMP/bench.log"; then grep -A12 'Error' "$TMP/bench.log" | head -30; fi
grep -E 'Performed|avg:' "$TMP/bench.log" | head -3 || true
