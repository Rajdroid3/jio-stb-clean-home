#!/usr/bin/env bash
# Exercise enable_persistent_adb with a stub adb (no box needed).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat >"$TMP/adb" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$ADB_LOG"
case "$*" in
  *"shell settings get global development_settings_enabled"*) printf '1\r\n' ;;
  *"shell settings get global adb_enabled"*) printf '1\r\n' ;;
esac
STUB
chmod +x "$TMP/adb"

PATH="$TMP:$PATH" ADB_LOG="$TMP/adb.log" bash -c '
  source "$1/scripts/lib.sh"
  enable_persistent_adb 192.168.10.2:5555
' _ "$ROOT"

log="$TMP/adb.log"
grep -q -- '-s 192.168.10.2:5555 shell settings put global development_settings_enabled 1' "$log"
grep -q -- '-s 192.168.10.2:5555 shell settings put global adb_enabled 1' "$log"
grep -q -- '-s 192.168.10.2:5555 shell settings get global development_settings_enabled' "$log"
grep -q -- '-s 192.168.10.2:5555 shell settings get global adb_enabled' "$log"

# A failed verification must return non-zero so unlock/clean do not print the
# success checkpoint.
cat >"$TMP/adb" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$ADB_LOG"
printf '0\r\n'
STUB
chmod +x "$TMP/adb"
if PATH="$TMP:$PATH" ADB_LOG="$TMP/adb-fail.log" bash -c '
  source "$1/scripts/lib.sh"
  enable_persistent_adb 192.168.10.2:5555
' _ "$ROOT"; then
  echo 'persistent adb: expected failure when settings do not verify' >&2
  exit 1
fi
echo 'persistent adb: OK'
