#!/usr/bin/env bash
# Install CleanYourTV v3.6.0, write its config, grant permissions and lock Home.
#
#   bash scripts/install-launcher.sh [ip:5555]
#
# Backs up nothing itself: run `stb.sh clean` (which calls backup_box first)
# or `scripts/jio-clean-home.sh` for the full flow.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

TARGET=""
for a in "$@"; do
  case "$a" in
    -h|--help) usage_block "$0"; exit 0 ;;
    --strict|-*) ;;
    *) TARGET="$a" ;;
  esac
done
if [ -z "$TARGET" ]; then
  TARGET="$(discover_adb_target)"
fi
TARGET="$(resolve_adb_target "$TARGET")"

APK="$LAUNCHER_DIR/app-release.apk"
CONFIG="$LAUNCHER_DIR/config.json"
[ -f "$APK" ] || die "Launcher APK missing at: $APK"
[ -f "$CONFIG" ] || die "Launcher config missing at: $CONFIG"

info "Installing CleanYourTV v3.6.0"
if ! adb -s "$TARGET" install -r "$APK" >/dev/null 2>&1; then
  die "CleanYourTV could not be installed."
fi
VERSION_CODE="$(box_shell "$TARGET" 'dumpsys package com.gathin.tvhome' 2>/dev/null \
  | tr -d '\r' | sed -n 's/.*versionCode=\([0-9][0-9]*\).*/\1/p' | head -n 1 || true)"
[ "$VERSION_CODE" = "15" ] \
  || die "CleanYourTV versionCode is '${VERSION_CODE:-unknown}', expected 15 (v3.6.0)."
ok "Installed CleanYourTV v3.6.0 (versionCode 15, HOME priority 1000)"

info "Writing CleanYourTV config.json (app_library + tile_menu)"
adb -s "$TARGET" push "$CONFIG" /data/local/tmp/jio-tvhome-config.json >/dev/null 2>&1 \
  || die "Could not push CleanYourTV config.json to the box."
box_shell "$TARGET" \
  'content write --uri content://com.gathin.tvhome.theme/config.json < /data/local/tmp/jio-tvhome-config.json' \
  >/dev/null 2>&1 || true
revision="$(date +%s)"
box_shell "$TARGET" "echo $revision | content write --uri content://com.gathin.tvhome.theme/theme_revision" \
  >/dev/null 2>&1 || true
box_shell "$TARGET" 'rm -f /data/local/tmp/jio-tvhome-config.json' >/dev/null 2>&1 || true
config_raw="$(box_shell "$TARGET" 'content read --uri content://com.gathin.tvhome.theme/config.json' 2>/dev/null \
  | tr -d ' \t\r\n' || true)"
if ! printf '%s' "$config_raw" | grep '"app_library":true' >/dev/null \
  || ! printf '%s' "$config_raw" | grep '"tile_menu":true' >/dev/null; then
  die "CleanYourTV config.json was not accepted by ThemeProvider."
fi
ok "CleanYourTV config: app_library=true, tile_menu=true"

info "Granting CleanYourTV permissions and GuardRevival"
for perm in \
  android.permission.ACCESS_FINE_LOCATION \
  android.permission.ACCESS_COARSE_LOCATION \
  android.permission.WRITE_SECURE_SETTINGS; do
  box_shell "$TARGET" "pm grant com.gathin.tvhome $perm" >/dev/null 2>&1 || true
done
box_shell "$TARGET" 'appops write-settings' >/dev/null 2>&1 || true
box_shell "$TARGET" 'cmd notification allow_listener com.gathin.tvhome/.GuardRevival' >/dev/null 2>&1 || true
box_set "$TARGET" secure user_setup_complete 1
box_set "$TARGET" secure tv_user_setup_complete 1
auto_ops=''
for op in AUTO_START APP_AUTO_START; do
  probe="$(box_shell "$TARGET" "appops get com.gathin.tvhome $op" 2>/dev/null | tr -d '\r' || true)"
  if printf '%s' "$probe" | grep 'Unknown operation' >/dev/null; then
    auto_ops="${auto_ops:+$auto_ops, }$op (not defined)"
    continue
  fi
  box_shell "$TARGET" "appops set com.gathin.tvhome $op allow" >/dev/null 2>&1 || true
  auto_ops="${auto_ops:+$auto_ops, }$op"
done
box_shell "$TARGET" 'appops write-settings' >/dev/null 2>&1 || true
ok "Location, WRITE_SECURE_SETTINGS and GuardRevival granted"
if printf '%s' "$auto_ops" | grep 'not defined' >/dev/null; then
  info "Auto-start appops: $auto_ops"
fi

info "Starting CleanYourTV before removing the stock launcher"
box_shell "$TARGET" 'am start -W -n com.gathin.tvhome/.MainActivity' >/dev/null 2>&1 || true

STOCK_LAUNCHER="$(pkg_with_role core stock_launcher | head -n 1)"
if [ -n "$STOCK_LAUNCHER" ]; then
  info "Removing the stock Jio launcher for this user (reversible)"
  box_shell "$TARGET" "pm uninstall --user 0 $STOCK_LAUNCHER" >/dev/null 2>&1 || true
  box_shell "$TARGET" "am force-stop $STOCK_LAUNCHER" >/dev/null 2>&1 || true
fi

info "Locking CleanYourTV as Home and binding HomeKeyService + InputKeyService"
box_shell "$TARGET" 'pm enable com.gathin.tvhome' >/dev/null 2>&1 || true
box_shell "$TARGET" 'cmd package set-home-activity --user 0 com.gathin.tvhome/.MainActivity' >/dev/null 2>&1 || true
box_shell "$TARGET" 'cmd package compile -m speed -f com.gathin.tvhome' >/dev/null 2>&1 || true
box_shell "$TARGET" \
  'settings put secure enabled_accessibility_services com.gathin.tvhome/.HomeKeyService:com.gathin.tvhome/.InputKeyService' \
  >/dev/null 2>&1 || true
box_shell "$TARGET" 'settings put secure accessibility_enabled 1' >/dev/null 2>&1 || true
box_shell "$TARGET" 'settings put secure screensaver_components com.gathin.tvhome/.ClockDream' >/dev/null 2>&1 || true
box_shell "$TARGET" 'settings put secure screensaver_enabled 1' >/dev/null 2>&1 || true

HOME_ACTIVITY="$(box_shell "$TARGET" \
  'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME' \
  2>/dev/null | tr -d '\r' | tail -n 1 || true)"
case "$HOME_ACTIVITY" in
  com.gathin.tvhome/*) ;;
  *) die "Home did not lock to CleanYourTV (got '${HOME_ACTIVITY:-empty}')." ;;
esac
ok "Home locked to $HOME_ACTIVITY"
box_shell "$TARGET" 'am force-stop com.gathin.tvhome; input keyevent KEYCODE_HOME' >/dev/null 2>&1 || true
