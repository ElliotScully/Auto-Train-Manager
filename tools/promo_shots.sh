#!/usr/bin/env bash
# Mod portal screenshots: junctions of a save copy with their own signals,
# the planner's preview, and the result (tools/promo/control.lua).
# Usage: tools/promo_shots.sh <save.zip> <out-dir>
# Opens a game window for a few seconds. Runs a copy of the game binary from
# /tmp with steam_appid.txt next to it, so the Steam build does not relaunch
# itself through Steam with the user's data directory, and the Steam client
# is never contacted. The save is copied and
# the user's mods are only symlinked (read-only).
set -euo pipefail

SAVE="${1:?usage: tools/promo_shots.sh <save.zip> <out-dir>}"
OUT="${2:?usage: tools/promo_shots.sh <save.zip> <out-dir>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GAME="${GAME:-/mnt/Fast Files/SteamLibrary/steamapps/common/Factorio}"
USER_MODS="${USER_MODS:-$HOME/.var/app/com.valvesoftware.Steam/.factorio/mods}"
BIN=/tmp/atm-factorio/bin/x64

if [ ! -x "$BIN/factorio" ]; then
  mkdir -p "$BIN"
  cp "$GAME/bin/x64_/factorio" "$GAME/bin/x64_/libsteam_api.so" "$BIN/"
fi
echo 427520 > "$BIN/steam_appid.txt"

TMP="$(mktemp -d /tmp/atm-promo.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/mods" "$TMP/write"
# Clean shots: a throwaway profile would announce every achievement and tip.
printf '[path]\nread-data=%s/data\nwrite-data=%s/write\n[other]\nhide-achievement-popups=true\n[interface]\nshow-tips-and-tricks-notifications=false\n' \
  "$GAME" "$TMP" > "$TMP/config.ini"
cp "$SAVE" "$TMP/save.zip"
for zip in "$USER_MODS"/*.zip; do
  case "$(basename "$zip")" in auto-train-manager_*) continue ;; esac
  ln -s "$zip" "$TMP/mods/"
done
[ -f "$USER_MODS/mod-settings.dat" ] && cp "$USER_MODS/mod-settings.dat" "$TMP/mods/"
ln -s "$ROOT" "$TMP/mods/auto-train-manager"
ln -s "$ROOT/tools/promo" "$TMP/mods/atm-promo"
python3 -I - "$USER_MODS/mod-list.json" "$TMP/mods/mod-list.json" <<'PY'
import json, sys
mods = json.load(open(sys.argv[1]))["mods"]
mods = [m for m in mods if m["name"] not in ("auto-train-manager", "atm-promo")]
mods += [{"name": "auto-train-manager", "enabled": True}, {"name": "atm-promo", "enabled": True}]
json.dump({"mods": mods}, open(sys.argv[2], "w"), indent=1)
PY

# A throwaway HOME hides the Steam client, so the Steam library gives up
# instead of crashing on a pipe into the Flatpak sandbox.
mkdir -p "$TMP/home"
(cd "$BIN" && HOME="$TMP/home" exec ./factorio -c "$TMP/config.ini" --mod-directory "$TMP/mods" --load-game "$TMP/save.zip" \
  --disable-audio > "$TMP/game.log" 2>&1) &
PID=$!
for _ in $(seq 1 240); do
  [ -f "$TMP/write/script-output/atm-promo/done.txt" ] && break
  kill -0 "$PID" 2>/dev/null || break
  sleep 1
done
kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true

if [ ! -f "$TMP/write/script-output/atm-promo/done.txt" ]; then
  echo "screenshots did not finish; log tail:"; tail -40 "$TMP/game.log"; exit 1
fi
mkdir -p "$OUT"
cp "$TMP"/write/script-output/atm-promo/* "$OUT/"
ls "$OUT" | wc -l
