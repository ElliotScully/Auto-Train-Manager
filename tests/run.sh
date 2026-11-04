#!/usr/bin/env bash
# Headless integration tests. Never touches the user's Factorio data.
# Usage: tests/run.sh            (FACTORIO=/path/to/factorio to override the binary)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FACTORIO="${FACTORIO:-/mnt/Fast Files/SteamLibrary/steamapps/common/Factorio/bin/x64/factorio}"
TEST_MOD="${ATM_TEST_MOD:-$ROOT/tests/atm-test}"

TMP="$(mktemp -d /tmp/atm-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/mods" "$TMP/write"
printf '[path]\nread-data=__PATH__executable__/../../data\nwrite-data=%s/write\n' "$TMP" > "$TMP/config.ini"
ln -s "$ROOT" "$TMP/mods/auto-train-manager"
ln -s "$TEST_MOD" "$TMP/mods/atm-test"
cat > "$TMP/mods/mod-list.json" <<'EOF'
{"mods": [
  {"name": "base", "enabled": true},
  {"name": "elevated-rails", "enabled": true},
  {"name": "quality", "enabled": true},
  {"name": "space-age", "enabled": true},
  {"name": "auto-train-manager", "enabled": true},
  {"name": "atm-test", "enabled": true}
]}
EOF

run() { "$FACTORIO" -c "$TMP/config.ini" --mod-directory "$TMP/mods" "$@"; }

run --create "$TMP/t.zip" > "$TMP/create.log" 2>&1 || { cat "$TMP/create.log"; exit 1; }
run --benchmark "$TMP/t.zip" --benchmark-ticks 1300 --disable-audio > "$TMP/bench.log" 2>&1 || true

grep -E 'ATM-TEST|Error|error' "$TMP/bench.log" || true

if grep -q 'ATM-TEST FAIL' "$TMP/bench.log"; then exit 1; fi
if ! grep -q 'ATM-TEST DONE' "$TMP/bench.log"; then
  echo "ATM-TEST DONE missing; full log:"; cat "$TMP/bench.log"; exit 1
fi
echo "All tests passed."
