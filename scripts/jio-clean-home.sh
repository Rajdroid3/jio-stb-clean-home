#!/usr/bin/env bash
# One command: per-unit backup, CleanYourTV v3.6.0, manifest uninstall/disable,
# stock Settings, AdGuard Private DNS, sleep off, optional apps, reboot, verify.
#
#   bash scripts/jio-clean-home.sh [ip:5555] [--no-reboot] [--force-backup]
#                                  [--unit NAME] [--apps-dir DIR]
#
# Run from `bash scripts/stb.sh clean` for the default target.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/lib.sh"

TARGET=""
NO_REBOOT=0
FORCE_BACKUP="${FORCE_BACKUP:-0}"
UNIT="${STB_UNIT:-}"
APPS_DIR_ARG="${APPS_DIR:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --no-reboot) NO_REBOOT=1; shift ;;
    --force-backup) FORCE_BACKUP=1; shift ;;
    --unit) UNIT="${2:-}"; shift 2 ;;
    --unit=*) UNIT="${1#--unit=}"; shift ;;
    --apps-dir) APPS_DIR_ARG="${2:-}"; shift 2 ;;
    --apps-dir=*) APPS_DIR_ARG="${1#--apps-dir=}"; shift ;;
    --strict) shift ;;
    -h|--help) usage_block "$0"; exit 0 ;;
    -*) die "Unknown option: $1" ;;
    *) TARGET="$1"; shift ;;
  esac
done
export FORCE_BACKUP
if [ -n "$UNIT" ]; then export STB_UNIT="$UNIT"; fi
if [ -n "$APPS_DIR_ARG" ]; then export APPS_DIR="$APPS_DIR_ARG"; fi

if [ -z "$TARGET" ]; then
  TARGET="$(discover_adb_target)"
fi
TARGET="$(resolve_adb_target "$TARGET")"

info "Backing up box state (launcher APK, disabled packages, CleanYourTV config, settings)"
backup_box "$TARGET"
BACKUP_DIR="$(box_backup_dir "$TARGET")"

bash "$HERE/install-launcher.sh" "$TARGET"
echo
bash "$HERE/jio-ads-off.sh" "$TARGET"
echo
install_optional_apps "$TARGET" "$BACKUP_DIR"
echo
setup_jio_installer "$TARGET"
echo
apply_clean_home_apps "$TARGET"
echo

if [ "$NO_REBOOT" -eq 1 ]; then
  warn "Skipped reboot (--no-reboot). Reboot the box, then run: bash scripts/stb.sh verify $TARGET"
else
  if ! reboot_box_and_wait "$TARGET" "${WAIT:-240}"; then
    die "ADB did not come back after the reboot. Wake the box, then run: bash scripts/stb.sh verify $TARGET"
  fi
  ok "Box rebooted and ADB is back"
  verify_ok=0
  if bash "$HERE/verify-stb.sh" "$TARGET"; then
    verify_ok=1
  else
    warn "Verification reported failure(s); see .state/backups/${BACKUP_DIR##*/}/verify.txt and screenshots."
  fi
fi

echo
echo "Done. Clean home, stock Settings, AdGuard DNS and sleep-off are applied."
echo "  Verify again:  bash scripts/stb.sh verify $TARGET"
echo "  Rollback:      .state/backups/${BACKUP_DIR##*/}/rollback.sh"
if [ "$NO_REBOOT" -eq 0 ] && [ "$verify_ok" -ne 1 ]; then
  exit 1
fi
