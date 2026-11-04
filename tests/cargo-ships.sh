#!/usr/bin/env bash
# Headless Cargo Ships tests: tests/cs-test with Cargo Ships enabled. The
# Cargo Ships zips are only symlinked (read-only) from the user's mods dir;
# nothing is written there.
# Usage: tests/cargo-ships.sh   (FACTORIO=/path/to/factorio, CS_MODS=/dir/with/zips to override)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FACTORIO="${FACTORIO:-/mnt/Fast Files/SteamLibrary/steamapps/common/Factorio/bin/x64/factorio}"
CS_MODS="${CS_MODS:-$HOME/.var/app/com.valvesoftware.Steam/.factorio/mods}"
TEST_MOD="${ATM_TEST_MOD:-$ROOT/tests/cs-test}"
ZIPS=(cargo-ships cargo-ships-graphics Robot256Lib cargo-ships-floating-electric-pole cargo-ships-oil-rig)

TMP="$(mktemp -d /tmp/atm-cs-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/mods" "$TMP/write"
printf '[path]\nread-data=__PATH__executable__/../../data\nwrite-data=%s/write\n' "$TMP" > "$TMP/config.ini"
ln -s "$ROOT" "$TMP/mods/auto-train-manager"
ln -s "$TEST_MOD" "$TMP/mods/cs-test"
list='{"mods": [{"name": "base", "enabled": true}, {"name": "elevated-rails", "enabled": true},
  {"name": "quality", "enabled": true}, {"name": "space-age", "enabled": true},
  {"name": "auto-train-manager", "enabled": true}, {"name": "cs-test", "enabled": true}'
for name in "${ZIPS[@]}"; do
  zip="$(ls "$CS_MODS/${name}"_[0-9]*.zip 2>/dev/null | sort -V | tail -n 1)"
  [ -n "$zip" ] || { echo "missing $name zip in $CS_MODS"; exit 1; }
  ln -s "$zip" "$TMP/mods/$(basename "$zip")"
  list="$list, {\"name\": \"$name\", \"enabled\": true}"
done
echo "$list]}" > "$TMP/mods/mod-list.json"

run() { "$FACTORIO" -c "$TMP/config.ini" --mod-directory "$TMP/mods" "$@"; }

run --create "$TMP/t.zip" > "$TMP/create.log" 2>&1 || { cat "$TMP/create.log"; exit 1; }
run --benchmark "$TMP/t.zip" --benchmark-ticks "${CS_TICKS:-4200}" --disable-audio > "$TMP/bench.log" 2>&1 || true

grep -E 'CS-|ATM-TEST|Error|error' "$TMP/bench.log" || true

if grep -q 'ATM-TEST FAIL' "$TMP/bench.log"; then exit 1; fi
if ! grep -q 'ATM-TEST DONE' "$TMP/bench.log"; then
  echo "ATM-TEST DONE missing; full log:"; cat "$TMP/bench.log"; exit 1
fi
echo "All Cargo Ships tests passed."
