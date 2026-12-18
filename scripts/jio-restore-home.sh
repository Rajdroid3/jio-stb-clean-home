#!/usr/bin/env bash
# Undo clean: run the per-unit rollback if a backup exists, otherwise put the
# stock launcher and manifest packages back and clear the clean settings.
#
#   bash scripts/jio-restore-home.sh [ip:5555] [--keep-apps]
set -euo pipefail
source "$(dirname "$0")/lib.sh"

TARGET=""
KEEP_APPS=0
for a in "$@"; do
  case "$a" in
    -h|--help) usage_block "$0"; exit 0 ;;
    --keep-apps) KEEP_APPS=1 ;;
    --strict|-*) ;;
    *) TARGET="$a" ;;
  esac
done
TARGET="$(resolve_adb_target "${TARGET:-}")"

BACKUP_DIR="$(box_backup_dir "$TARGET")"
if [ -f "$BACKUP_DIR/rollback.sh" ]; then
  info "Running per-unit rollback: .state/backups/${BACKUP_DIR##*/}/rollback.sh"
  args=(--target "$TARGET")
  [ "$KEEP_APPS" -eq 1 ] && args+=(--keep-apps)
  bash "$BACKUP_DIR/rollback.sh" "${args[@]}"
  exit 0
fi

info "No per-unit backup found; restoring manifest packages and default settings"
STOCK_LAUNCHER="$(pkg_with_role core stock_launcher | head -n 1)"

info "Reinstalling and re-enabling packages"
for p in $(pkg_list core) $(pkg_list ott) $(pkg_list disable); do
  box_shell "$TARGET" "cmd package install-existing --user 0 $p" >/dev/null 2>&1 || true
  box_shell "$TARGET" "pm enable --user 0 $p" >/dev/null 2>&1 || true
done

if [ -n "$STOCK_LAUNCHER" ]; then
  info "Restoring the stock Jio launcher"
  box_shell "$TARGET" "cmd package install-existing --user 0 $STOCK_LAUNCHER" >/dev/null 2>&1 || true
  box_shell "$TARGET" "pm enable --user 0 $STOCK_LAUNCHER" >/dev/null 2>&1 || true
  component="$(box_shell "$TARGET" \
    "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME $STOCK_LAUNCHER" \
    2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  case "$component" in
    */*) box_shell "$TARGET" "cmd package set-home-activity --user 0 $component" >/dev/null 2>&1 || true ;;
  esac
fi

box_set "$TARGET" global ota_disable_automatic_update 0
box_shell "$TARGET" 'settings delete global private_dns_mode' >/dev/null 2>&1 || true
box_shell "$TARGET" 'settings delete global private_dns_specifier' >/dev/null 2>&1 || true
box_set "$TARGET" system screen_off_timeout 600000
box_set "$TARGET" global stay_on_while_plugged_in 0
box_shell "$TARGET" 'settings delete secure sleep_timeout' >/dev/null 2>&1 || true
box_set "$TARGET" secure screensaver_activate_on_sleep 1
box_shell "$TARGET" 'settings put secure enabled_accessibility_services null; settings put secure accessibility_enabled 0' >/dev/null 2>&1 || true
box_shell "$TARGET" 'settings put secure screensaver_components null; settings put secure screensaver_enabled 0' >/dev/null 2>&1 || true
box_shell "$TARGET" 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' >/dev/null 2>&1 || true

ok "Stock launcher restored and packages re-enabled"
echo "  CleanYourTV is still installed. Remove it with:"
echo "    adb -s $TARGET uninstall com.gathin.tvhome"
