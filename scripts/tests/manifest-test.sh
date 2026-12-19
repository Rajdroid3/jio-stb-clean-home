#!/usr/bin/env bash
# Exercise manifest helpers, per-unit backup, generated rollback and optional
# app installs with a stub adb (no box needed).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export STUB_STOCK_LAUNCHER
STUB_STOCK_LAUNCHER="$(awk '$1 == "core" && $3 == "stock_launcher" { print $2; exit }' "$ROOT/packages.txt")"
[ -n "$STUB_STOCK_LAUNCHER" ] || { echo 'no stock_launcher role in packages.txt' >&2; exit 1; }

printf 'fake-apk' > "$TMP/Launcher.apk"
printf '{"old":true}\n' > "$TMP/config.json"
printf 'fake-jpg' > "$TMP/wall.jpg"
export STUB_LAUNCHER_APK="$TMP/Launcher.apk"
export STUB_CONFIG="$TMP/config.json"
export STUB_WALLPAPER="$TMP/wall.jpg"

cat >"$TMP/adb" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$ADB_LOG"
if [ "$1" = "-s" ]; then shift 2; fi
cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
  connect|disconnect|reboot) exit 0 ;;
  devices)
    printf 'List of devices attached\n192.168.10.2:5555\tdevice\n'
    exit 0 ;;
  pull)
    remote="${1:-}"
    local="${2:-}"
    case "$remote" in
      */Launcher/Launcher.apk) cp "$STUB_LAUNCHER_APK" "$local" ;;
      */files/config.json) cp "$STUB_CONFIG" "$local" ;;
      */files/wallpapers/wall.jpg) cp "$STUB_WALLPAPER" "$local" ;;
      *) exit 1 ;;
    esac
    exit 0 ;;
  install)
    printf 'Success\n'
    exit 0 ;;
  shell)
    command_str="$*"
    case "$command_str" in
      *"getprop ro.product.model"*) printf 'JMSC200A\r\n' ;;
      *"getprop ro.build.display.id"*) printf '25.1.23\r\n' ;;
      *"resolve-activity"*"HOME"*)
        printf 'com.example.stock/.HomeActivity\r\n' ;;
      *"pm path com.gathin.tvhome"*)
        if [ "${STUB_PHASE:-backup}" = rollback ]; then
          printf 'package:/data/app/gathin/base.apk\r\n'
        fi ;;
      *"pm path $STUB_STOCK_LAUNCHER"*)
        if [ "${STUB_PHASE:-backup}" = backup ]; then
          printf 'package:/system/app/Launcher/Launcher.apk\r\n'
        fi ;;
      *"pm list packages -d"*) printf 'package:org.example.disabled\r\n' ;;
      *"pm list packages"*)
        printf 'package:com.gathin.tvhome\r\npackage:org.example.keep\r\npackage:org.example.disabled\r\n' ;;
      *"ls -1 /sdcard/Android/data/com.gathin.tvhome/files/wallpapers"*)
        printf 'wall.jpg\r\n' ;;
      *"settings get global ota_disable_automatic_update"*) printf '0\r\n' ;;
      *"settings get global private_dns_mode"*) printf 'off\r\n' ;;
      *"settings get"*) printf 'null\r\n' ;;
      *"dumpsys package"*) printf 'versionName=1.2.3\r\n' ;;
      *) : ;;
    esac
    exit 0 ;;
esac
exit 0
STUB
chmod +x "$TMP/adb"

export STUB_PHASE=backup
export ADB_LOG="$TMP/adb.log"
: > "$ADB_LOG"

PATH="$TMP:$PATH" bash -c '
  source "$1/scripts/lib.sh"
  set -euo pipefail
  BACKUP_ROOT="$2/backups"
  export BACKUP_ROOT
  STB_UNIT="test-unit"
  export STB_UNIT
  FORCE_BACKUP=1

  for group in core ott disable keep; do
    [ -n "$(pkg_list "$group")" ] || { echo "empty group: $group" >&2; exit 1; }
  done
  stock="$(pkg_with_role core stock_launcher | head -n 1)"
  [ -n "$stock" ] || { echo "no stock_launcher role" >&2; exit 1; }
  settings="$(pkg_with_role disable stock_settings | head -n 1)"
  [ -n "$settings" ] || { echo "no stock_settings role" >&2; exit 1; }

  backup_box 192.168.10.2:5555
  dir="$BACKUP_ROOT/test-unit"
  [ -f "$dir/rollback.sh" ] && [ -f "$dir/rollback.ps1" ] || { echo "rollback missing" >&2; exit 1; }
  [ -f "$dir/meta.json" ] || { echo "meta missing" >&2; exit 1; }
  [ -f "$dir/stock_home_component.txt" ] || { echo "stock home component missing" >&2; exit 1; }
  grep -qx "com.example.stock/.HomeActivity" "$dir/stock_home_component.txt"
  [ -f "$dir/launcher_manifest.txt" ] || { echo "launcher manifest missing" >&2; exit 1; }
  [ -f "$dir/disabled_packages.txt" ] || { echo "disabled list missing" >&2; exit 1; }
  grep -qx "org.example.disabled" "$dir/disabled_packages.txt"
  [ -f "$dir/tvhome/config.json" ] || { echo "tvhome config backup missing" >&2; exit 1; }
  [ -f "$dir/tvhome/wallpapers/wall.jpg" ] || { echo "wallpaper backup missing" >&2; exit 1; }
  grep -q "global|ota_disable_automatic_update|0" "$dir/settings_before.txt"
  grep -q "global|private_dns_mode|off" "$dir/settings_before.txt"
  grep -q "$stock" "$dir/launcher_manifest.txt"
  bash -n "$dir/rollback.sh"
  grep -q "$stock" "$dir/rollback.sh"
  grep -q "$settings" "$dir/rollback.sh"
  ! grep -q "__MANAGED_SH__\|__STOCK_LAUNCHER__\|__UNIT__" "$dir/rollback.sh"
  ! grep -q "__MANAGED_PS__\|__STOCK_LAUNCHER__\|__UNIT__" "$dir/rollback.ps1"

  # A stock box with an existing backup (a different unit with the same
  # model/build) archives the old backup and takes a fresh one.
  FORCE_BACKUP=0
  backup_box 192.168.10.2:5555 >/dev/null
  archived="$(find "$BACKUP_ROOT" -maxdepth 1 -type d -name "test-unit-*" | head -n 1)"
  [ -n "$archived" ] && [ -f "$archived/rollback.sh" ] || { echo "previous backup was not archived" >&2; exit 1; }
  [ -f "$dir/rollback.sh" ] || { echo "fresh backup missing after archive" >&2; exit 1; }

  # An already-cleaned box (CleanYourTV installed) reuses its own backup.
  before="$(find "$BACKUP_ROOT" -maxdepth 1 -type d -name "test-unit*" | wc -l | tr -d " ")"
  export STUB_PHASE=rollback
  backup_box 192.168.10.2:5555 >/dev/null
  export STUB_PHASE=backup
  after="$(find "$BACKUP_ROOT" -maxdepth 1 -type d -name "test-unit*" | wc -l | tr -d " ")"
  [ "$before" = "$after" ] || { echo "already-cleaned box should reuse its backup" >&2; exit 1; }
' _ "$ROOT" "$TMP"

# Run the generated rollback against the stub and check the key actions.
export STUB_PHASE=rollback
: > "$ADB_LOG"
PATH="$TMP:$PATH" bash "$TMP/backups/test-unit/rollback.sh" --target 192.168.10.2:5555 >/dev/null
grep -q -- "shell cmd package install-existing --user 0 $STUB_STOCK_LAUNCHER" "$ADB_LOG"
grep -q -- "shell pm enable --user 0 $STUB_STOCK_LAUNCHER" "$ADB_LOG"
grep -q -- 'install -r ' "$ADB_LOG"
grep -q -- 'shell settings put global ota_disable_automatic_update 0' "$ADB_LOG"
grep -q -- 'shell settings put global private_dns_mode off' "$ADB_LOG"
grep -q -- 'shell content write --uri content://com.gathin.tvhome.theme/config.json' "$ADB_LOG"
grep -q -- 'shell content write --uri content://com.gathin.tvhome.theme/wallpapers/wall.jpg' "$ADB_LOG"

# Optional apps: install the present APK, grant permissions/appops, skip the
# missing one and record it in added_packages.txt.
mkdir -p "$TMP/apps"
printf 'fake-cx' > "$TMP/apps/cx-test.apk"
cat > "$TMP/apps.txt" <<'APPS'
# apk | package | version | permissions | appops
cx-test.apk | org.example.cx | 1.2.3 | android.permission.READ_EXTERNAL_STORAGE,android.permission.WRITE_EXTERNAL_STORAGE | MANAGE_EXTERNAL_STORAGE=allow,LEGACY_STORAGE=allow
missing.apk | org.example.missing | 9.9.9 | |
APPS
: > "$ADB_LOG"
PATH="$TMP:$PATH" bash -c '
  source "$1/scripts/lib.sh"
  set -euo pipefail
  APPS_FILE="$2/apps.txt"; export APPS_FILE
  APPS_DIR="$2/apps"; export APPS_DIR
  install_optional_apps 192.168.10.2:5555 "$2/backups/test-unit"
' _ "$ROOT" "$TMP"
grep -q -- 'install -r ' "$ADB_LOG"
grep -q -- 'shell pm grant org.example.cx android.permission.READ_EXTERNAL_STORAGE' "$ADB_LOG"
grep -q -- 'shell pm grant org.example.cx android.permission.WRITE_EXTERNAL_STORAGE' "$ADB_LOG"
grep -q -- 'shell appops set org.example.cx MANAGE_EXTERNAL_STORAGE allow' "$ADB_LOG"
grep -q -- 'shell appops set org.example.cx LEGACY_STORAGE allow' "$ADB_LOG"
grep -q -- 'shell appops write-settings' "$ADB_LOG"
grep -qx 'org.example.cx' "$TMP/backups/test-unit/added_packages.txt"
if grep -q 'org.example.missing' "$ADB_LOG"; then
  echo 'missing optional APK should be skipped' >&2
  exit 1
fi

echo 'manifest/backup/rollback/apps: OK'
