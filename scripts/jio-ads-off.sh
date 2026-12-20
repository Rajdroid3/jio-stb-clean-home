#!/usr/bin/env bash
# Uninstall Jio bloat/OTT apps, disable the Jio settings app, and apply
# OTA-off, AdGuard Private DNS, sleep-off and persistent ADB settings.
#
#   bash scripts/jio-ads-off.sh [ip:5555]
#
# Reads package groups from packages.txt. The full `clean` flow calls this
# after install-launcher.sh; run it standalone only on a box that already has
# CleanYourTV as Home.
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

JHS=0
if is_jhs_box "$TARGET"; then
  JHS=1
  info "JHS-series box: keeping the TR-069 client (jhs_keep role); it re-opens ADB :5555 on every cold boot"
fi

info "Uninstalling Jio bloat, OTA/telemetry, command-push and OTT apps for user 0"

STOCK_LAUNCHER="$(pkg_with_role core stock_launcher | head -n 1)"
CLEAN_HOME_INSTALLED=no
if box_shell "$TARGET" 'pm path com.gathin.tvhome' 2>/dev/null | grep '^package:' >/dev/null; then
  CLEAN_HOME_INSTALLED=yes
fi

removed=0
for p in $(pkg_list core) $(pkg_list ott); do
  if [ "$p" = "$STOCK_LAUNCHER" ] && [ "$CLEAN_HOME_INSTALLED" != yes ]; then
    warn "Skipping $p: install CleanYourTV first (bash scripts/install-launcher.sh $TARGET)"
    continue
  fi
  if [ "$JHS" -eq 1 ] && jhs_protected_pkg "$p"; then
    warn "Keeping $p on JHS: it re-opens ADB :5555 on every cold boot"
    continue
  fi
  out="$(box_shell "$TARGET" "pm uninstall --user 0 $p" 2>/dev/null | tr -d '\r' || true)"
  case "$out" in
    *Success*) removed=$((removed + 1)) ;;
  esac
  box_shell "$TARGET" "am force-stop $p" >/dev/null 2>&1 || true
done
ok "Uninstalled $removed package(s) for user 0 (Netflix kept)"

info "Disabling Jio STB Settings so Wi-Fi/Settings open stock Android TV Settings"
disabled=0
for p in $(pkg_list disable); do
  out="$(box_shell "$TARGET" "pm disable-user --user 0 $p" 2>/dev/null | tr -d '\r' || true)"
  case "$out" in
    *disabled*) disabled=$((disabled + 1)) ;;
  esac
  box_shell "$TARGET" "am force-stop $p" >/dev/null 2>&1 || true
done
ok "Disabled $disabled package(s)"

info "Setting OTA off, AdGuard Private DNS, sleep off and persistent ADB"
box_set "$TARGET" global ota_disable_automatic_update 1
enable_persistent_adb "$TARGET" \
  || die "Could not store persistent Developer Options/ADB settings. Re-run: bash scripts/stb.sh clean $TARGET"
box_set "$TARGET" global private_dns_mode hostname
box_set "$TARGET" global private_dns_specifier dns.adguard-dns.com
box_set "$TARGET" system screen_off_timeout 2147483647
box_set "$TARGET" global stay_on_while_plugged_in 7
box_set "$TARGET" secure sleep_timeout -1
box_set "$TARGET" secure screensaver_activate_on_sleep 0
ok "OTA frozen, AdGuard DNS set, inactivity sleep off, ADB persistent"
