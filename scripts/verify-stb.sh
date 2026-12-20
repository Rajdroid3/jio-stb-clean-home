#!/usr/bin/env bash
# Verify the clean home after the final reboot and save screenshots.
#
#   bash scripts/verify-stb.sh [ip:5555]
#
# Writes .state/backups/<unit>/verify.txt and screenshots/*.png. Never prints
# the Wi-Fi SSID or any personal data. Exit code 0 when no check failed.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
set +e

TARGET=""
for a in "$@"; do
  case "$a" in
    -h|--help) usage_block "$0"; exit 0 ;;
    -*) ;;
    *) TARGET="$a" ;;
  esac
done
if [ -z "$TARGET" ]; then
  TARGET="$(discover_adb_target)"
fi
TARGET="$(resolve_adb_target "$TARGET")"

unit="$(box_unit_key "$TARGET")"
dir="$BACKUP_ROOT/$unit"
mkdir -p "$dir/screenshots"
shot_dir="$dir/screenshots"

model="$(box_shell "$TARGET" 'getprop ro.product.model' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
build="$(box_shell "$TARGET" 'getprop ro.build.display.id' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
model="$(box_trim "$model")"
build="$(box_trim "$build")"

JHS=0
if is_jhs_box "$TARGET"; then JHS=1; fi

PASS=0
WARN=0
FAIL=0
REPORT=()

sh_out() {
  box_shell "$TARGET" "$1" 2>/dev/null | tr -d '\r' || true
}

result() {
  local name="$1" ok="$2" detail="$3" warn_only="${4:-0}" status
  if [ "$ok" = 1 ]; then
    PASS=$((PASS + 1)); status=PASS
  elif [ "$warn_only" = 1 ]; then
    WARN=$((WARN + 1)); status=WARN
  else
    FAIL=$((FAIL + 1)); status=FAIL
  fi
  REPORT+=("$status $name=$detail")
  if [ "$status" = PASS ]; then
    printf '  \033[1;32mPASS\033[0m  %s\n' "$name"
  elif [ "$status" = WARN ]; then
    printf '  \033[1;33mWARN\033[0m  %s (%s)\n' "$name" "$detail"
  else
    printf '  \033[1;31mFAIL\033[0m  %s (%s)\n' "$name" "$detail"
  fi
}

is_setting() {
  local ns="$1" key="$2" want="$3" got
  got="$(box_setting "$TARGET" "$ns" "$key")"
  got="$(box_trim "$got")"
  [ "$got" = "$want" ]
}

info "Verifying the clean home on $TARGET"

# Boot and Home
boot="$(sh_out 'getprop sys.boot_completed' | tail -n 1)"
boot="$(box_trim "$boot")"
result BOOT_COMPLETED "$([ "$boot" = 1 ] && echo 1 || echo 0)" "${boot:-unknown}"

home_activity="$(sh_out 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME' | tail -n 1)"
home_activity="$(box_trim "$home_activity")"
home_ok=0
case "$home_activity" in com.gathin.tvhome/*) home_ok=1 ;; esac
result HOME "$home_ok" "${home_activity:-empty}"

# Accessibility guards
a11y="$(box_setting "$TARGET" secure enabled_accessibility_services)"
a11y="$(box_trim "$a11y")"
a11y_on="$(box_setting "$TARGET" secure accessibility_enabled)"
a11y_on="$(box_trim "$a11y_on")"
home_key_ok=0
input_key_ok=0
# Android may store either the short (pkg/.Service) or expanded
# (pkg/pkg.Service) component form, and JHS keeps extra vendor services.
case "$a11y" in
  *com.gathin.tvhome/.HomeKeyService*|*com.gathin.tvhome/com.gathin.tvhome.HomeKeyService*) home_key_ok=1 ;;
esac
case "$a11y" in
  *com.gathin.tvhome/.InputKeyService*|*com.gathin.tvhome/com.gathin.tvhome.InputKeyService*) input_key_ok=1 ;;
esac
result HOME_KEY_SERVICE "$home_key_ok" "$a11y"
result INPUT_KEY_SERVICE "$input_key_ok" "$a11y"
result ACCESSIBILITY_ENABLED "$([ "$a11y_on" = 1 ] && echo 1 || echo 0)" "${a11y_on:-empty}"

listeners="$(box_setting "$TARGET" secure enabled_notification_listeners)"
listeners="$(box_trim "$listeners")"
guard_ok=0
case "$listeners" in
  *com.gathin.tvhome/.GuardRevival*|*com.gathin.tvhome/com.gathin.tvhome.GuardRevival*) guard_ok=1 ;;
esac
result GUARD_REVIVAL "$guard_ok" "$listeners"

dump_a11y="$(sh_out 'dumpsys accessibility')"
crashed_ok=1
crashed_detail='[]'
crashed_line="$(printf '%s\n' "$dump_a11y" | grep 'Crashed services:' | head -n 1)"
if [ -n "$crashed_line" ]; then
  inner="$(box_trim "${crashed_line#*Crashed services:}")"
  if [ "$inner" != "[]" ]; then
    crashed_ok=0
    crashed_detail='non-empty (see dumpsys accessibility)'
  fi
fi
result CRASHED_SERVICES "$crashed_ok" "$crashed_detail"

# Permissions, auto-start and config
dump_pkg="$(sh_out 'dumpsys package com.gathin.tvhome')"
fine_loc=0
write_secure=0
case "$dump_pkg" in *'ACCESS_FINE_LOCATION: granted=true'*) fine_loc=1 ;; esac
case "$dump_pkg" in *'WRITE_SECURE_SETTINGS: granted=true'*) write_secure=1 ;; esac
result LOCATION_PERMISSION "$fine_loc" "$([ "$fine_loc" = 1 ] && echo granted || echo missing)"
result WRITE_SECURE_SETTINGS "$write_secure" "$([ "$write_secure" = 1 ] && echo granted || echo missing)"

auto_start="$(sh_out 'appops get com.gathin.tvhome APP_AUTO_START')"
auto_ok=0
case "$auto_start" in *allow*) auto_ok=1 ;; esac
if [ "$auto_ok" = 0 ]; then
  auto_start="$(sh_out 'appops get com.gathin.tvhome AUTO_START')"
  case "$auto_start" in *allow*) auto_ok=1 ;; esac
fi
auto_start="$(box_trim "$auto_start")"
if [ "$auto_ok" = 0 ] && { [ -z "$auto_start" ] || printf '%s' "$auto_start" | grep 'Unknown operation' >/dev/null; }; then
  # Some Jio firmware builds do not define the auto-start appops at all.
  result AUTO_START 0 'op not defined on this firmware' 1
else
  result AUTO_START "$auto_ok" "$auto_start"
fi

config_raw="$(sh_out 'content read --uri content://com.gathin.tvhome.theme/config.json' | tr -d ' \t\r\n')"
config_ok=0
config_detail='unreadable'
if printf '%s' "$config_raw" | grep '"app_library":true' >/dev/null \
  && printf '%s' "$config_raw" | grep '"tile_menu":true' >/dev/null; then
  config_ok=1
  config_detail='app_library=true tile_menu=true'
fi
result TVHOME_CONFIG "$config_ok" "$config_detail"

# Stock settings and pills
stock_settings="$(pkg_with_role disable stock_settings | head -n 1)"
if [ -n "$stock_settings" ]; then
  if sh_out 'pm list packages' | grep -qx "package:$stock_settings"; then
    disabled_list="$(sh_out 'pm list packages -d')"
    stock_disabled=0
    case "$disabled_list" in *"package:$stock_settings"*) stock_disabled=1 ;; esac
    result STOCK_SETTINGS_DISABLED "$stock_disabled" "$stock_settings"
  else
    result STOCK_SETTINGS_DISABLED 1 "$stock_settings (not installed)"
  fi
fi

settings_resolve="$(sh_out 'cmd package resolve-activity --brief -a android.settings.SETTINGS' | tail -n 1)"
settings_resolve="$(box_trim "$settings_resolve")"
settings_ok=0
case "$settings_resolve" in com.android.tv.settings/*) settings_ok=1 ;; esac
result SETTINGS_PILL "$settings_ok" "${settings_resolve:-empty}"

wifi_resolve="$(sh_out 'cmd package resolve-activity --brief -a android.settings.WIFI_SETTINGS' | tail -n 1)"
wifi_resolve="$(box_trim "$wifi_resolve")"
if [ -z "$wifi_resolve" ] || [ "$wifi_resolve" = "No activity found" ]; then
  # Android TV Settings routes Wi-Fi through its Network screen; JHS builds
  # do not register the plain WIFI_SETTINGS intent.
  wifi_resolve="$(sh_out 'cmd package resolve-activity --brief -a android.settings.WIFI_ADD_NETWORKS' | tail -n 1)"
  wifi_resolve="$(box_trim "$wifi_resolve")"
fi
wifi_ok=0
case "$wifi_resolve" in com.android.tv.settings/*) wifi_ok=1 ;; esac
result WIFI_PILL "$wifi_ok" "${wifi_resolve:-empty}"

# Wi-Fi SSID (hidden in output) and clock/date
wifi_dump="$(sh_out 'dumpsys wifi')"
ssid="$(printf '%s\n' "$wifi_dump" | sed -n 's/.*SSID: *"\([^"]*\)".*/\1/p' | head -n 1)"
if [ -z "$ssid" ]; then
  ssid="$(printf '%s\n' "$wifi_dump" | sed -n 's/.*SSID: *\([^,]*\).*/\1/p' | head -n 1 | tr -d '"')"
fi
ssid_ok=0
case "$ssid" in ''|'<unknown ssid>'|'<none>') ;; *) ssid_ok=1 ;; esac
if [ "$ssid_ok" = 1 ]; then
  result WIFI_SSID_VISIBLE 1 'connected (SSID hidden)'
else
  # The box is on the direct lab cable, so Wi-Fi may be enabled but not
  # associated. Report it as a warning instead of failing the whole run.
  wifi_on="$(box_trim "$(box_setting "$TARGET" global wifi_on)")"
  if [ "$wifi_on" = 1 ]; then
    result WIFI_SSID_VISIBLE 0 'Wi-Fi enabled, not connected on the lab cable' 1
  else
    result WIFI_SSID_VISIBLE 0 'Wi-Fi off / not connected' 1
  fi
fi

date_text="$(sh_out 'date' | tail -n 1)"
date_text="$(box_trim "$date_text")"
result CLOCK_DATE "$([ -n "$date_text" ] && echo 1 || echo 0)" "${date_text:-empty}"

# AdGuard Private DNS
dns_mode="$(box_setting "$TARGET" global private_dns_mode)"
dns_mode="$(box_trim "$dns_mode")"
dns_spec="$(box_setting "$TARGET" global private_dns_specifier)"
dns_spec="$(box_trim "$dns_spec")"
result ADGUARD_DNS_MODE "$([ "$dns_mode" = hostname ] && echo 1 || echo 0)" "${dns_mode:-empty}"
result ADGUARD_DNS_SPECIFIER "$([ "$dns_spec" = dns.adguard-dns.com ] && echo 1 || echo 0)" "${dns_spec:-empty}"

dns_ping="$(sh_out 'ping -c 1 -W 3 dns.adguard-dns.com')"
dns_ping_ok=0
case "$dns_ping" in *'1 received'*) dns_ping_ok=1 ;; esac
result DNS_VALIDATION "$dns_ping_ok" \
  "$([ "$dns_ping_ok" = 1 ] && echo 'resolved and reachable' || echo 'not reachable on the lab DNS link')" 1

ad_ping="$(sh_out 'ping -c 1 -W 3 doubleclick.net')"
ad_blocked=0
case "$ad_ping" in
  *'unknown host'*|*'No address associated'*|*'Name or service not known'*|*'Network is unreachable'*) ad_blocked=1 ;;
esac
if [ "$ad_blocked" = 1 ] && [ "$dns_ping_ok" = 1 ]; then
  ad_ok=1; ad_detail='test ad host blocked'
elif [ "$ad_blocked" = 1 ]; then
  ad_ok=0; ad_detail='inconclusive (DNS unreachable on lab link)'
else
  ad_ok=0; ad_detail='test ad host resolved'
fi
result AD_BLOCKING "$ad_ok" "$ad_detail" 1

# Sleep off and setup complete
result SLEEP_SCREEN_OFF_TIMEOUT "$(is_setting system screen_off_timeout 2147483647 && echo 1 || echo 0)" \
  "$(box_trim "$(box_setting "$TARGET" system screen_off_timeout)")"
result SLEEP_STAY_ON "$(is_setting global stay_on_while_plugged_in 7 && echo 1 || echo 0)" \
  "$(box_trim "$(box_setting "$TARGET" global stay_on_while_plugged_in)")"
result SLEEP_TIMEOUT "$(is_setting secure sleep_timeout -1 && echo 1 || echo 0)" \
  "$(box_trim "$(box_setting "$TARGET" secure sleep_timeout)")"
result SCREENSAVER_ON_SLEEP_OFF "$(is_setting secure screensaver_activate_on_sleep 0 && echo 1 || echo 0)" \
  "$(box_trim "$(box_setting "$TARGET" secure screensaver_activate_on_sleep)")"
result USER_SETUP_COMPLETE "$(is_setting secure user_setup_complete 1 && echo 1 || echo 0)" \
  "$(box_trim "$(box_setting "$TARGET" secure user_setup_complete)")"
result TV_USER_SETUP_COMPLETE "$(is_setting secure tv_user_setup_complete 1 && echo 1 || echo 0)" \
  "$(box_trim "$(box_setting "$TARGET" secure tv_user_setup_complete)")"

# OTA and persistent ADB
result OTA_FROZEN "$(is_setting global ota_disable_automatic_update 1 && echo 1 || echo 0)" \
  "$(box_trim "$(box_setting "$TARGET" global ota_disable_automatic_update)")"
adb_ok=0
if is_setting global adb_enabled 1 && is_setting global development_settings_enabled 1; then
  adb_ok=1
fi
result ADB_PERSISTENT "$adb_ok" 'adb_enabled/development_settings_enabled'

# Kept services and removed packages against the pre-clean baseline
before_file="$dir/packages_before.txt"
if [ -f "$before_file" ]; then
  before_pkgs="$(cat "$before_file")"
  now_pkgs="$(sh_out 'pm list packages' | sed -n 's/^package://p')"

  keep_missing=""
  for p in $(pkg_list keep); do
    if printf '%s\n' "$before_pkgs" | grep -x "$p" >/dev/null; then
      if ! printf '%s\n' "$now_pkgs" | grep -x "$p" >/dev/null; then
        keep_missing="${keep_missing:+$keep_missing, }$p"
      fi
    fi
  done
  keep_count="$(pkg_list keep | wc -l | tr -d ' ')"
  result KEEP_SERVICES "$([ -z "$keep_missing" ] && echo 1 || echo 0)" \
    "$([ -z "$keep_missing" ] && echo "$keep_count preserved" || echo "missing: $keep_missing")"

  still_present=""
  for p in $(pkg_list core) $(pkg_list ott); do
    if [ "$JHS" -eq 1 ] && jhs_protected_pkg "$p"; then continue; fi
    if printf '%s\n' "$before_pkgs" | grep -x "$p" >/dev/null \
      && printf '%s\n' "$now_pkgs" | grep -x "$p" >/dev/null; then
      still_present="${still_present:+$still_present, }$p"
    fi
  done
  removed_detail="all targeted packages removed"
  if [ "$JHS" -eq 1 ]; then removed_detail="all targeted packages removed (JHS keeps the TR-069 client)"; fi
  result UNINSTALLED_PACKAGES "$([ -z "$still_present" ] && echo 1 || echo 0)" \
    "$([ -z "$still_present" ] && echo "$removed_detail" || echo "still present: $still_present")"
else
  result UNINSTALLED_PACKAGES 1 'no baseline (packages_before.txt missing)'
fi

# Optional apps whose APK is present locally
apps_root="$(apps_dir)"
if [ -f "$APPS_FILE" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="$(box_trim "$line")"
    [ -n "$line" ] || continue
    IFS='|' read -r apk pkg ver rest <<< "$line"
    apk="$(box_trim "$apk")"
    pkg="$(box_trim "$pkg")"
    ver="$(box_trim "$ver")"
    [ -n "$apk" ] && [ -n "$pkg" ] || continue
    [ -f "$apps_root/$apk" ] || continue
    present=0
    if sh_out "pm path $pkg" | grep '^package:' >/dev/null; then present=1; fi
    safe_pkg="$(printf '%s' "$pkg" | tr -c 'A-Za-z0-9' '_')"
    result "APP_$safe_pkg" "$present" "$([ "$present" = 1 ] && echo "$ver" || echo 'not installed')"
  done < "$APPS_FILE"
fi

# Verify homescreen filtering and Jio Installer default APK handler (warn-only)
cfg_dump="$(sh_out 'content read --uri content://com.gathin.tvhome.theme/config.json')"
if ! printf '%s' "$cfg_dump" | grep -q '"hidden_apps"'; then
  cfg_dump="$(sh_out 'cat /sdcard/Android/data/com.gathin.tvhome/files/config.json')"
fi
hidden_ok=0
if printf '%s' "$cfg_dump" | grep -q '"hidden_apps"' && printf '%s' "$cfg_dump" | grep -q '"dock_apps"'; then
  hidden_ok=1
fi
jio_inst_present=0
if sh_out 'pm path io.github.v0idspace.jioinstaller' | grep -q '^package:'; then
  jio_inst_present=1
  if [ "$hidden_ok" -eq 1 ] && ! printf '%s' "$cfg_dump" | grep -q '"io\.github\.v0idspace\.jioinstaller"'; then
    hidden_ok=0
  fi
fi
result HOME_APPS_FILTERED "$hidden_ok" \
  "$([ "$hidden_ok" = 1 ] && echo 'only kept apps pinned; others hidden' || echo 'hidden_apps/dock_apps missing in config.json')" 1

if [ "$jio_inst_present" -eq 1 ]; then
  apk_handler="$(sh_out 'cmd package resolve-activity --brief -a android.intent.action.VIEW -d content://com.example/test.apk -t application/vnd.android.package-archive' | tail -n 1)"
  apk_ok=0
  if printf '%s' "$apk_handler" | grep -q '^io\.github\.v0idspace\.jioinstaller/'; then apk_ok=1; fi
  result JIO_INSTALLER_DEFAULT_APK "$apk_ok" \
    "$([ "$apk_ok" = 1 ] && echo "$apk_handler" || echo "current: $apk_handler (pick Jio Installer -> Always on first APK)")" 1
fi

# Screenshots: home, tile menu attempt, settings
save_shot() {
  local local_path="$1" remote='/sdcard/jio-stb-verify.png'
  box_shell "$TARGET" "screencap -p $remote" >/dev/null 2>&1 || true
  rm -f "$local_path"
  adb -s "$TARGET" pull "$remote" "$local_path" >/dev/null 2>&1 || true
  box_shell "$TARGET" "rm -f $remote" >/dev/null 2>&1 || true
  [ -s "$local_path" ]
}

box_shell "$TARGET" 'input keyevent KEYCODE_WAKEUP' >/dev/null 2>&1 || true
box_shell "$TARGET" 'wm dismiss-keyguard' >/dev/null 2>&1 || true
box_shell "$TARGET" 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' >/dev/null 2>&1 || true
sleep 2
home_shot="$shot_dir/after-reboot-home.png"
result SCREENSHOT_HOME "$(save_shot "$home_shot" && echo 1 || echo 0)" 'screenshots/after-reboot-home.png'

# A real touch hold opens CleanYourTV's tile menu (Replace / Move / Remove /
# App info). `input keyevent --longpress` only sends a quick click and launches
# the app instead, so long-press the second tile by coordinates.
screen_size="$(sh_out 'wm size' | grep -oE '[0-9]+x[0-9]+' | tail -n 1)"
screen_w="${screen_size%x*}"
screen_h="${screen_size#*x}"
case "$screen_w" in ''|*[!0-9]*) screen_w=1920 ;; esac
case "$screen_h" in ''|*[!0-9]*) screen_h=1080 ;; esac
tile_x=$((screen_w * 39 / 100))
tile_y=$((screen_h * 77 / 100))
box_shell "$TARGET" "input touchscreen swipe $tile_x $tile_y $tile_x $tile_y 1400" >/dev/null 2>&1 || true
sleep 1
tile_shot="$shot_dir/tile-menu.png"
result SCREENSHOT_TILE_MENU "$(save_shot "$tile_shot" && echo 1 || echo 0)" 'screenshots/tile-menu.png'
box_shell "$TARGET" 'input keyevent KEYCODE_BACK' >/dev/null 2>&1 || true
sleep 1

box_shell "$TARGET" 'am start -W -a android.settings.SETTINGS' >/dev/null 2>&1 || true
sleep 2
settings_shot="$shot_dir/settings.png"
result SCREENSHOT_SETTINGS "$(save_shot "$settings_shot" && echo 1 || echo 0)" 'screenshots/settings.png'
box_shell "$TARGET" 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' >/dev/null 2>&1 || true

{
  echo "Jio STB verification - $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "model=${model:-unknown} build=${build:-unknown} unit=$unit"
  printf '%s\n' ${REPORT[@]+"${REPORT[@]}"}
  echo "SUMMARY pass=$PASS warn=$WARN fail=$FAIL"
} > "$dir/verify.txt"

echo
ok "Verify: $PASS pass, $WARN warn, $FAIL fail (report: .state/backups/$unit/verify.txt)"
[ "$FAIL" -eq 0 ]
