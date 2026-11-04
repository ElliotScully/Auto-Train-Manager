#!/usr/bin/env bash
# Plan window test in a real game window (the GUI needs a player): drives
# the taken-spot controls through the "auto-train-manager-ui" press
# interface and writes screenshots of the window to <out-dir>.
# Usage: tests/gui.sh <out-dir>
# Opens a game window for a few seconds, isolated like tests/screenshot.sh
# (game binary copy in /tmp with steam_appid.txt, throwaway HOME).
set -euo pipefail

OUT="${1:?usage: tests/gui.sh <out-dir>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GAME="${GAME:-/mnt/Fast Files/SteamLibrary/steamapps/common/Factorio}"
BIN=/tmp/atm-factorio/bin/x64

if [ ! -x "$BIN/factorio" ]; then
  mkdir -p "$BIN"
  cp "$GAME/bin/x64_/factorio" "$GAME/bin/x64_/libsteam_api.so" "$BIN/"
fi
echo 427520 > "$BIN/steam_appid.txt"

TMP="$(mktemp -d /tmp/atm-gui.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/mods" "$TMP/write" "$TMP/home"
printf '[path]\nread-data=%s/data\nwrite-data=%s/write\n' "$GAME" "$TMP" > "$TMP/config.ini"
ln -s "$ROOT" "$TMP/mods/auto-train-manager"
ln -s "$ROOT/tests/gui" "$TMP/mods/atm-gui"
cat > "$TMP/mods/mod-list.json" <<'JSON'
{"mods": [
  {"name": "base", "enabled": true}, {"name": "elevated-rails", "enabled": true},
  {"name": "quality", "enabled": true}, {"name": "space-age", "enabled": true},
  {"name": "auto-train-manager", "enabled": true}, {"name": "atm-gui", "enabled": true}
]}
JSON

(cd "$BIN" && HOME="$TMP/home" ./factorio -c "$TMP/config.ini" --mod-directory "$TMP/mods" \
  --create "$TMP/t.zip" > "$TMP/create.log" 2>&1) || { tail -20 "$TMP/create.log"; exit 1; }
(cd "$BIN" && HOME="$TMP/home" exec ./factorio -c "$TMP/config.ini" --mod-directory "$TMP/mods" \
  --load-game "$TMP/t.zip" --disable-audio > "$TMP/game.log" 2>&1) &
PID=$!
DONE="$TMP/write/script-output/atm-gui/done.txt"
for _ in $(seq 1 180); do
  [ -f "$DONE" ] && break
  kill -0 "$PID" 2>/dev/null || break
  sleep 1
done
sleep 2 # let the last screenshot be written
kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true

if [ ! -f "$DONE" ]; then
  echo "GUI test did not finish; log tail:"; tail -40 "$TMP/game.log"; exit 1
fi
mkdir -p "$OUT"
cp "$TMP"/write/script-output/atm-gui/* "$OUT/"
cat "$OUT/result.txt"
grep -q "RESULT PASS" "$OUT/result.txt"
