#!/usr/bin/env bash
# Shared helpers. Sourced by the other scripts; not meant to be run directly.
# shellcheck shell=bash

set -euo pipefail

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$LIB_DIR/.." && pwd)"
GUIDE_DIR="$REPO_ROOT/vendor/STB-Comprehensive-Guide/Enable DeveloperOptions"
COMPOSE_FILE="$GUIDE_DIR/tls/docker-compose.yml"
LAUNCHER_DIR="$REPO_ROOT/vendor/STB-Comprehensive-Guide/Custom Launcher"
STATE_DIR="$REPO_ROOT/.state"
PACKAGES_FILE="$REPO_ROOT/packages.txt"
APPS_FILE="$REPO_ROOT/apps.txt"
BACKUP_ROOT="$STATE_DIR/backups"
NBI_URL="${NBI_URL:-http://127.0.0.1:7557}"
STB_IP="${STB_IP:-192.168.10.2}"
LAPTOP_IP="192.168.10.1"
SUBNET_MASK="255.255.255.0"
DIRECT_CON="jio-stb-direct"

PLATFORM="unknown"
case "$(uname -s)" in
  Linux)  PLATFORM="linux" ;;
  Darwin) PLATFORM="macos" ;;
esac
is_macos() { [ "$PLATFORM" = "macos" ]; }
is_linux() { [ "$PLATFORM" = "linux" ]; }

# sudo on macOS hands scripts a minimal PATH that misses Homebrew and
# /usr/local/bin, so docker, adb and python3 would disappear. Put them back.
if is_macos; then
  for _dir in /opt/homebrew/bin /usr/local/bin; do
    case ":$PATH:" in
      *":$_dir:"*) ;;
      *) PATH="$_dir:$PATH" ;;
    esac
  done
  # setup records the real Homebrew prefix here (custom prefixes are rare, but
  # then docker/adb would otherwise vanish again under sudo).
  if [ -f "$STATE_DIR/macos-path" ]; then
    _dir="$(tr -d '\n' < "$STATE_DIR/macos-path")"
    if [ -n "$_dir" ] && [ -d "$_dir" ]; then
      PATH="$_dir:$PATH"
    fi
  fi
  export PATH
  unset _dir
fi

# The macOS Docker engine belongs to the logged-in user: a command run under
# sudo must drop back to that user, or it cannot see the Docker context/socket.
DOCKER_USER=""
if is_macos && [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
  DOCKER_USER="$SUDO_USER"
fi

info()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
ok()    { printf '\033[1;32m  ok\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33m  !!\033[0m %s\n' "$*" >&2; }
die()   { printf '\033[1;31m  xx\033[0m %s\n' "$*" >&2; exit 1; }

require_root() {
  [ "$(id -u)" -eq 0 ] || die "This step needs root. Run it with:  sudo bash $0 $*"
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing '$1'. Install it first, then retry."
}

# Print one package group from packages.txt. The manifest is the only place
# package names are written down, so clean/restore/docs cannot drift apart.
pkg_list() {
  local group="$1"
  [ -f "$PACKAGES_FILE" ] || die "Missing package list: $PACKAGES_FILE"
  awk -v g="$group" '$1 == g { print $2 }' "$PACKAGES_FILE"
}

# Print the package(s) carrying a stable role from packages.txt.
pkg_with_role() {
  local group="$1" role="$2"
  [ -f "$PACKAGES_FILE" ] || die "Missing package list: $PACKAGES_FILE"
  awk -v g="$group" -v r="$role" '$1 == g && $3 == r { print $2 }' "$PACKAGES_FILE"
}

apps_dir() {
  local dir="${APPS_DIR:-$REPO_ROOT/vendor/apps}"
  case "$dir" in
    /*) ;;
    *) dir="$REPO_ROOT/$dir" ;;
  esac
  printf '%s\n' "$dir"
}

box_trim() {
  printf '%s' "$1" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

box_setting() {
  local target="$1" ns="$2" key="$3"
  box_shell "$target" "settings get $ns $key" 2>/dev/null | tr -d '\r' | tail -n 1 || true
}

box_set() {
  local target="$1" ns="$2" key="$3" value="$4"
  box_shell "$target" "settings put $ns $key $value" >/dev/null 2>&1 || true
}

# JHS-series (JioOS 2.0) boxes differ from JMS boxes: the TR-069 client marked
# with the jhs_keep role re-opens ADB :5555 on every cold boot from
# persist.iwedia.tr.adb.state, so uninstalling it locks ADB out after the next
# reboot. Never remove it there.
is_jhs_box() {
  local target="$1" model build
  model="$(box_shell "$target" 'getprop ro.product.model' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  build="$(box_shell "$target" 'getprop ro.build.display.id' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  printf '%s %s\n' "$model" "$build" | grep -qiE 'jhs|jhcs'
}

# Add CleanYourTV's accessibility services without dropping existing vendor
# services (JHS keeps its LED/key monitor service in the same setting).
bind_clean_home_accessibility() {
  local target="$1" current kept entry merged old_ifs
  current="$(box_setting "$target" secure enabled_accessibility_services | tr -d '\r' | tail -n 1 || true)"
  current="$(box_trim "$current")"
  kept=""
  old_ifs="$IFS"
  IFS=':'
  for entry in $current; do
    [ -n "$entry" ] || continue
    case "$entry" in
      null) continue ;;
      com.gathin.tvhome/.HomeKeyService|com.gathin.tvhome/com.gathin.tvhome.HomeKeyService|com.gathin.tvhome/.InputKeyService|com.gathin.tvhome/com.gathin.tvhome.InputKeyService) continue ;;
    esac
    kept="${kept:+$kept:}$entry"
  done
  IFS="$old_ifs"
  merged="${kept:+$kept:}com.gathin.tvhome/.HomeKeyService:com.gathin.tvhome/.InputKeyService"
  box_shell "$target" "settings put secure enabled_accessibility_services '$merged'" >/dev/null 2>&1 || true
}

jhs_protected_pkg() {
  local keep
  keep="$(pkg_with_role core jhs_keep | head -n 1)"
  [ -n "$keep" ] && [ "$1" = "$keep" ]
}

# Stable per-unit backup folder name from model + build (never the serial).
box_unit_key() {
  local target="$1" model build key
  model="$(box_shell "$target" 'getprop ro.product.model' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  build="$(box_shell "$target" 'getprop ro.build.display.id' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  if [ -n "${STB_UNIT:-}" ]; then
    key="$STB_UNIT"
  else
    key="${model}-${build}"
  fi
  key="$(printf '%s' "$key" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_*//;s/_*$//')"
  [ -n "$key" ] || key="unit"
  printf '%s\n' "$key"
}

box_backup_dir() {
  printf '%s/%s\n' "$BACKUP_ROOT" "$(box_unit_key "$1")"
}

pull_remote_file() {
  local target="$1" remote="$2" local="$3"
  rm -f "$local"
  adb -s "$target" pull "$remote" "$local" >/dev/null 2>&1 || true
  if [ -f "$local" ] && [ -s "$local" ]; then
    return 0
  fi
  rm -f "$local"
  return 1
}

make_rollback_files() {
  local dir="$1" unit="$2" managed_ps="" managed_sh="" pkg stock_launcher stock_settings
  for pkg in $(pkg_list core) $(pkg_list ott) $(pkg_list disable); do
    managed_ps="${managed_ps:+$managed_ps, }'$pkg'"
    managed_sh="${managed_sh:+$managed_sh }'$pkg'"
  done
  stock_launcher="$(pkg_with_role core stock_launcher | head -n 1)"
  stock_settings="$(pkg_with_role disable stock_settings | head -n 1)"
  [ -f "$REPO_ROOT/scripts/rollback.ps1.template" ] || die "Missing rollback.ps1.template"
  [ -f "$REPO_ROOT/scripts/rollback.sh.template" ] || die "Missing rollback.sh.template"
  sed -e "s|__MANAGED_PS__|$managed_ps|g" \
      -e "s|__STOCK_LAUNCHER__|$stock_launcher|g" \
      -e "s|__STOCK_SETTINGS__|$stock_settings|g" \
      -e "s|__UNIT__|$unit|g" \
      "$REPO_ROOT/scripts/rollback.ps1.template" > "$dir/rollback.ps1"
  sed -e "s|__MANAGED_SH__|$managed_sh|g" \
      -e "s|__STOCK_LAUNCHER__|$stock_launcher|g" \
      -e "s|__STOCK_SETTINGS__|$stock_settings|g" \
      -e "s|__UNIT__|$unit|g" \
      "$REPO_ROOT/scripts/rollback.sh.template" > "$dir/rollback.sh"
  chmod +x "$dir/rollback.sh" 2>/dev/null || true
}

# Save everything clean is about to change into .state/backups/<unit>/.
backup_box() {
  local target="$1" unit dir model build created home_component stock_launcher launcher_pkgs pkg remote base safe index launcher_count=0
  unit="$(box_unit_key "$target")"
  dir="$BACKUP_ROOT/$unit"
  if [ -f "$dir/rollback.sh" ] && [ "${FORCE_BACKUP:-0}" != "1" ]; then
    if box_shell "$target" 'pm path com.gathin.tvhome' 2>/dev/null | grep -q '^package:'; then
      make_rollback_files "$dir" "$unit"
      ok "Using existing backup: .state/backups/$unit"
      return 0
    fi
    # The box is still stock, so a backup already here belongs to a different
    # unit with the same model/build. Keep that rollback for the old unit and
    # take a fresh backup for this one.
    archive="$BACKUP_ROOT/$unit-$(date -u +%Y%m%d-%H%M%S)"
    suffix=1
    while [ -e "$archive" ]; do
      archive="$BACKUP_ROOT/$unit-$(date -u +%Y%m%d-%H%M%S)-$suffix"
      suffix=$((suffix + 1))
    done
    if mv "$dir" "$archive"; then
      info "Archived previous backup: .state/backups/${archive##*/}"
    else
      die "Could not archive the existing backup at .state/backups/$unit. Move it aside or re-run with --force-backup."
    fi
  fi
  rm -rf "$dir"
  mkdir -p "$dir/launcher" "$dir/tvhome" "$dir/screenshots"

  model="$(box_shell "$target" 'getprop ro.product.model' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  build="$(box_shell "$target" 'getprop ro.build.display.id' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  created="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '{\n  "unit": "%s",\n  "model": "%s",\n  "build": "%s",\n  "created_utc": "%s"\n}\n' \
    "$unit" "$model" "$build" "$created" > "$dir/meta.json"

  stock_launcher="$(pkg_with_role core stock_launcher | head -n 1)"
  home_component=""
  if [ -n "$stock_launcher" ]; then
    home_component="$(box_shell "$target" "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME $stock_launcher" 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  fi
  if ! printf '%s' "$home_component" | grep -q '/'; then
    home_component="$(box_shell "$target" 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  fi
  if printf '%s' "$home_component" | grep -q '/' && ! printf '%s' "$home_component" | grep -q '^com\.gathin\.tvhome/'; then
    printf '%s\n' "$home_component" > "$dir/stock_home_component.txt"
  fi

  launcher_pkgs="$stock_launcher"
  if box_shell "$target" 'pm path com.gathin.tvhome' 2>/dev/null | grep -q '^package:'; then
    launcher_pkgs="$launcher_pkgs
com.gathin.tvhome"
  fi
  : > "$dir/launcher_manifest.txt"
  for pkg in $launcher_pkgs; do
    index=0
    while IFS= read -r remote; do
      [ -n "$remote" ] || continue
      base="${remote##*/}"
      safe="$(printf '%s-%s-%s' "$pkg" "$index" "$base" | tr -c 'A-Za-z0-9._-' '_')"
      if pull_remote_file "$target" "$remote" "$dir/launcher/$safe"; then
        printf '%s|launcher/%s\n' "$pkg" "$safe" >> "$dir/launcher_manifest.txt"
        launcher_count=$((launcher_count + 1))
      fi
      index=$((index + 1))
    done < <(box_shell "$target" "pm path $pkg" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p')
  done

  box_shell "$target" 'pm list packages -d' 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | sort -u > "$dir/disabled_packages.txt" || true
  box_shell "$target" 'pm list packages' 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | sort -u > "$dir/packages_before.txt" || true

  if grep -qx 'com.gathin.tvhome' "$dir/packages_before.txt" 2>/dev/null; then
    local tmp="/data/local/tmp/jio-tvhome-backup" names name
    box_shell "$target" "content read --uri content://com.gathin.tvhome.theme/config.json > $tmp-config.json 2>/dev/null" >/dev/null 2>&1 || true
    if ! pull_remote_file "$target" "$tmp-config.json" "$dir/tvhome/config.json"; then
      pull_remote_file "$target" '/sdcard/Android/data/com.gathin.tvhome/files/config.json' "$dir/tvhome/config.json" || true
    fi
    if [ -f "$dir/tvhome/config.json" ] && ! tr -d ' \t\r\n' < "$dir/tvhome/config.json" | grep -q '^{.*}$'; then
      rm -f "$dir/tvhome/config.json"
    fi

    box_shell "$target" "content read --uri content://com.gathin.tvhome.theme/wallpaper.jpg > $tmp-wallpaper.jpg 2>/dev/null" >/dev/null 2>&1 || true
    pull_remote_file "$target" "$tmp-wallpaper.jpg" "$dir/tvhome/wallpaper.jpg" \
      || pull_remote_file "$target" '/sdcard/Android/data/com.gathin.tvhome/files/wallpaper.jpg' "$dir/tvhome/wallpaper.jpg" \
      || true

    names="$(box_shell "$target" 'ls -1 /sdcard/Android/data/com.gathin.tvhome/files/wallpapers 2>/dev/null' 2>/dev/null | tr -d '\r' | grep -E '\.(jpg|jpeg|png|webp)$|^captions\.txt$' || true)"
    if [ -n "$names" ]; then
      mkdir -p "$dir/tvhome/wallpapers"
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        box_shell "$target" "content read --uri content://com.gathin.tvhome.theme/wallpapers/$name > $tmp-$name 2>/dev/null" >/dev/null 2>&1 || true
        if ! pull_remote_file "$target" "$tmp-$name" "$dir/tvhome/wallpapers/$name"; then
          pull_remote_file "$target" "/sdcard/Android/data/com.gathin.tvhome/files/wallpapers/$name" "$dir/tvhome/wallpapers/$name" || true
        fi
      done <<EOF
$names
EOF
    fi
    box_shell "$target" "rm -f $tmp-* 2>/dev/null" >/dev/null 2>&1 || true
  fi

  : > "$dir/settings_before.txt"
  for spec in \
    "global:ota_disable_automatic_update" \
    "global:adb_enabled" \
    "global:development_settings_enabled" \
    "global:private_dns_mode" \
    "global:private_dns_specifier" \
    "global:stay_on_while_plugged_in" \
    "global:auto_time" \
    "global:auto_time_zone" \
    "secure:enabled_accessibility_services" \
    "secure:accessibility_enabled" \
    "secure:enabled_notification_listeners" \
    "secure:screensaver_components" \
    "secure:screensaver_enabled" \
    "secure:screensaver_activate_on_sleep" \
    "secure:sleep_timeout" \
    "secure:user_setup_complete" \
    "secure:tv_user_setup_complete" \
    "system:screen_off_timeout"; do
    ns="${spec%%:*}"
    key="${spec#*:}"
    value="$(box_setting "$target" "$ns" "$key")"
    printf '%s|%s|%s\n' "$ns" "$key" "$value" >> "$dir/settings_before.txt"
  done

  : > "$dir/added_packages.txt"
  make_rollback_files "$dir" "$unit"
  ok "Backed up launcher APKs ($launcher_count), disabled packages and settings to .state/backups/$unit"
}

install_optional_apps() {
  local target="$1" backup_dir="$2" root line apk pkg ver grants appops added_file installed=0 skipped=0
  local actual perm op mode spec
  [ -f "$APPS_FILE" ] || return 0
  root="$(apps_dir)"
  added_file="$backup_dir/added_packages.txt"
  [ -f "$added_file" ] || : > "$added_file"
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="$(box_trim "$line")"
    [ -n "$line" ] || continue
    IFS='|' read -r apk pkg ver grants appops <<< "$line"
    apk="$(box_trim "$apk")"
    pkg="$(box_trim "$pkg")"
    ver="$(box_trim "$ver")"
    grants="$(box_trim "$grants")"
    appops="$(box_trim "$appops")"
    [ -n "$apk" ] && [ -n "$pkg" ] || continue
    if [ ! -f "$root/$apk" ]; then
      warn "Optional app skipped (APK not found): $apk"
      skipped=$((skipped + 1))
      continue
    fi
    info "Installing optional app $apk"
    if ! adb -s "$target" install -r "$root/$apk" >/dev/null 2>&1; then
      warn "Could not install $apk"
      continue
    fi
    actual="$(box_shell "$target" "dumpsys package $pkg" 2>/dev/null | tr -d '\r' | sed -n 's/.*versionName=\([^ ]*\).*/\1/p' | head -n 1 || true)"
    if [ -n "$actual" ] && [ "$actual" != "$ver" ]; then
      warn "$pkg version is $actual (expected $ver)"
    fi
    for perm in $(printf '%s' "$grants" | tr ',' ' '); do
      box_shell "$target" "pm grant $pkg $perm" >/dev/null 2>&1 || true
    done
    for spec in $(printf '%s' "$appops" | tr ',' ' '); do
      case "$spec" in
        *=*) op="${spec%%=*}"; mode="${spec#*=}" ;;
        *) op="$spec"; mode="allow" ;;
      esac
      [ -n "$op" ] && box_shell "$target" "appops set $pkg $op $mode" >/dev/null 2>&1 || true
    done
    if [ -n "$appops" ]; then
      box_shell "$target" 'appops write-settings' >/dev/null 2>&1 || true
    fi
    if ! grep -qx "$pkg" "$backup_dir/packages_before.txt" 2>/dev/null; then
      printf '%s\n' "$pkg" >> "$added_file"
    fi
    ok "Installed $apk ($pkg $ver)"
    installed=$((installed + 1))
  done < "$APPS_FILE"
  if [ "$installed" -gt 0 ]; then
    warn "Jio Installer may show a one-time ALLOW prompt on the TV when it installs an APK."
  fi
  if [ "$skipped" -gt 0 ]; then
    warn "$skipped optional APK(s) not present in $root (see apps.txt)."
  fi
  return 0
}

reboot_box_and_wait() {
  local target="$1" timeout="${2:-240}" i=0 state boot
  info "Rebooting the box once"
  adb -s "$target" reboot >/dev/null 2>&1 || true
  sleep 6
  while [ "$i" -lt "$timeout" ]; do
    state="$(adb_connect "$target" || true)"
    if [ "$state" = "device" ]; then
      boot="$(box_shell "$target" getprop sys.boot_completed 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
      if [ "$boot" = "1" ]; then
        sleep 3
        return 0
      fi
    fi
    sleep 3
    i=$((i + 3))
  done
  return 1
}

# First wired Ethernet interface reported by NetworkManager (Linux) or
# networksetup (macOS). USB-to-Ethernet adapters count on both.
wired_iface() {
  local i
  if is_macos; then
    mac_wired_iface
    return
  fi
  if command -v nmcli >/dev/null 2>&1; then
    for i in $(nmcli -t -f DEVICE,TYPE device status 2>/dev/null | awk -F: '$2=="ethernet"{print $1}'); do
      printf '%s\n' "$i"; return 0
    done
  fi
  for i in /sys/class/net/*; do
    [ -e "$i/device" ] || continue
    [ "$(cat "$i/type" 2>/dev/null)" = "1" ] || continue
    basename "$i"; return 0
  done
  return 1
}

# Name of the connection/profile currently bound to an interface (may be empty).
active_conn_for() {
  local iface="$1"
  if is_macos; then
    mac_iface_service "$iface"
    return
  fi
  nmcli -t -f GENERAL.CONNECTION device show "$iface" 2>/dev/null | cut -d: -f2-
}

has_address() {
  local iface="$1" addr="$2"
  # grep without -q: under `set -o pipefail`, exiting early can SIGPIPE the
  # producer and turn a match into a false negative.
  if is_macos; then
    ifconfig "$iface" 2>/dev/null | grep "inet ${addr} " >/dev/null
  else
    ip -4 addr show "$iface" 2>/dev/null | grep "inet ${addr}/" >/dev/null
  fi
}

# True when the interface currently carries the default route (i.e. it is our internet).
carries_default_route() {
  local iface="$1"
  if is_macos; then
    local active
    active="$(route -n get default 2>/dev/null | awk '/interface: /{print $2; exit}')"
    [ "$active" = "$iface" ]
    return
  fi
  ip route show default 2>/dev/null | grep "dev ${iface}\b" >/dev/null
}

# Print the leading comment block of a script as its help text.
usage_block() {
  awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$1"
}

# Pick a Python that can actually import pycryptodome. On macOS a `.state/venv`
# created by setup is preferred, because Homebrew Python is PEP 668 managed and
# users with mise/pyenv often have a `python3` shim that cannot see packages.
py_bin() {
  local c
  if is_macos; then
    if [ -x "$STATE_DIR/venv/bin/python3" ] \
      && "$STATE_DIR/venv/bin/python3" -c 'import Crypto.Cipher.AES' >/dev/null 2>&1; then
      printf '%s\n' "$STATE_DIR/venv/bin/python3"
      return 0
    fi
    for c in /opt/homebrew/bin/python3 /usr/local/bin/python3 python3 /usr/bin/python3; do
      if command -v "$c" >/dev/null 2>&1 \
        && "$c" -c 'import Crypto.Cipher.AES' >/dev/null 2>&1; then
        printf '%s\n' "$c"
        return 0
      fi
    done
    for c in /opt/homebrew/bin/python3 /usr/local/bin/python3 python3 /usr/bin/python3; do
      if command -v "$c" >/dev/null 2>&1; then
        printf '%s\n' "$c"
        return 0
      fi
    done
    printf 'python3\n'
    return 0
  fi
  if /usr/bin/python3 -c 'import Crypto.Cipher.AES' >/dev/null 2>&1; then
    printf '/usr/bin/python3\n'
  elif python3 -c 'import Crypto.Cipher.AES' >/dev/null 2>&1; then
    printf 'python3\n'
  elif [ -x /usr/bin/python3 ]; then
    printf '/usr/bin/python3\n'
  else
    printf 'python3\n'
  fi
}

# Absolute path to a command. `sudo -u` resets PATH, so a bare name like
# `docker` may not resolve when a root script drops back to the user.
command_path() {
  command -v "$1" 2>/dev/null || printf '%s\n' "$1"
}

# Run the Docker CLI with the right privileges on each OS. Linux falls back to
# sudo when the daemon is root-only; macOS never runs Docker as root.
docker_run() {
  if is_macos; then
    local bin
    bin="$(command_path docker)"
    if [ -n "$DOCKER_USER" ]; then
      sudo -u "$DOCKER_USER" -H "$bin" "$@"
    else
      "$bin" "$@"
    fi
    return
  fi
  if [ "$(id -u)" -eq 0 ] || docker info >/dev/null 2>&1; then
    docker "$@"
  else
    sudo docker "$@"
  fi
}

# GenieACS skips a SetParameterValues task when its cached value already equals
# the task value, and then deletes the task as done. After an earlier unlock
# (or if the box was reset) the cache can still say USBDebugging=true, so the
# queued true never reaches the box. Reset the cached value to false for the
# device with the newest setParameterValues task so the queued true is sent.
# The device id stays inside mongosh; nothing personal is printed.
reset_usbdebug_cache() {
  local js='const t=db.tasks.find({name:"setParameterValues"}).sort({timestamp:-1}).limit(1).toArray()[0];if(!t){print("cache_reset=none");quit(0);}const r=db.devices.updateOne({_id:t.device,"Device.JioSTB.USB.USBDebugging._type":"xsd:boolean"},{$set:{"Device.JioSTB.USB.USBDebugging._value":false,"Device.JioSTB.USB.USBDebugging._writable":true}});print("cache_reset="+r.modifiedCount);'
  docker_run exec genieacs-mongo mongosh --quiet genieacs --eval "$js" </dev/null 2>/dev/null | grep -q '^cache_reset='
}

# Docker Compose can be the v2 plugin (`docker compose`) or the standalone
# binary (`docker-compose`), which is what a Homebrew setup often gives you.
compose_cmd() {
  if docker compose version >/dev/null 2>&1; then
    printf 'docker compose\n'
  elif command -v docker-compose >/dev/null 2>&1; then
    printf 'docker-compose\n'
  fi
}

compose_run() {
  if docker_run compose version >/dev/null 2>&1; then
    docker_run compose "$@"
    return
  fi
  if [ -n "$DOCKER_USER" ]; then
    sudo -u "$DOCKER_USER" -H "$(command_path docker-compose)" "$@"
  elif [ "$(id -u)" -eq 0 ] || docker info >/dev/null 2>&1; then
    docker-compose "$@"
  else
    sudo docker-compose "$@"
  fi
}

docker_daemon_up() {
  if is_macos; then
    docker_run info >/dev/null 2>&1
  else
    docker info >/dev/null 2>&1
  fi
}

# Kill the Python DHCP/DNS/TLS helper. Safe to run when nothing is running.
stop_helpers() {
  pkill -f pass_front.py 2>/dev/null || true
  pkill -f eth_server.py  2>/dev/null || true
}

# Stop the helper and the ACS containers. start-acs calls stop_helpers only, so
# a restart does not pay for tearing the containers down.
stop_stack() {
  stop_helpers
  compose_run -f "$COMPOSE_FILE" down
}

# Read-only lookup of the current adb transport state (never disconnects).
adb_device_state() {
  local target="$1"
  adb devices -l 2>/dev/null | awk -v t="$target" '$1==t {print $2}'
}

# adb may keep a stale "offline" transport for an address we already know.
adb_connect() {
  local target="$1"
  adb disconnect "$target" >/dev/null 2>&1 || true
  adb connect "$target" >/dev/null 2>&1 || true
  sleep 1
  adb_device_state "$target"
}

# First ADB-over-LAN target advertised by mDNS (may be empty).
discover_adb_target() {
  adb mdns services 2>/dev/null | awk '/_adb\._tcp/ {print $3; exit}' || true
}

# Resolve an explicit target (or discover one), attach, and print it. Exits with
# a readable error when the box is missing or still unauthorised. Every script
# that talks to the box uses this instead of copying the connect dance.
resolve_adb_target() {
  local target="${1:-}" state
  require_cmd adb
  [ -n "$target" ] || target="$(discover_adb_target)"
  [ -n "$target" ] || die "Box not found. Pass its address: $0 192.168.10.2:5555"
  state="$(adb_connect "$target" || true)"
  [ "$state" = "device" ] || die "ADB is not connected to $target (state: ${state:-none})"
  printf '%s\n' "$target"
}

# adb shell with the target already selected.
box_shell() {
  local target="$1"
  shift
  adb -s "$target" shell "$@"
}

# Make Developer Options and ADB survive reboots without the local ACS. The
# firmware resets adb_enabled on a clean boot unless both settings are stored
# explicitly; persist.adb.tcp.port is rejected, so use Android Settings.
enable_persistent_adb() {
  local target="$1" key value failed=0
  for key in development_settings_enabled adb_enabled; do
    box_shell "$target" "settings put global $key 1" >/dev/null 2>&1 || true
    value="$(box_shell "$target" "settings get global $key" 2>/dev/null | tr -d '\r' | tail -1 || true)"
    if [ "$value" != "1" ]; then
      warn "Could not set $key=1 (got '${value:-empty}'); ADB may not survive a reboot"
      failed=1
    fi
  done
  [ "$failed" -eq 0 ]
}

# True when a TCP port accepts a connection. macOS nc wants -G (seconds) for
# the connect timeout; Linux nc uses -w. Neither platform has GNU timeout.
port_open() {
  local host="$1" port="$2"
  if command -v nc >/dev/null 2>&1; then
    if is_macos; then
      nc -z -G 1 "$host" "$port" >/dev/null 2>&1
    else
      nc -z -w 1 "$host" "$port" >/dev/null 2>&1
    fi
  else
    (exec 3<>"/dev/tcp/$host/$port") >/dev/null 2>&1
  fi
}

wait_for_port() {
  local host="$1" port="$2" timeout="${3:-300}" i=0
  while [ "$i" -lt "$timeout" ]; do
    if port_open "$host" "$port"; then
      return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

# True when a TCP/UDP socket is listening. Uses netstat on macOS because lsof
# without root cannot see the root-owned DHCP/DNS helper.
port_listening() {
  local proto="$1" port="$2"
  if is_macos; then
    if [ "$proto" = "udp" ]; then
      netstat -an -p udp 2>/dev/null | grep -E "[.:]${port}[[:space:]]" >/dev/null
    else
      netstat -an -p tcp 2>/dev/null | grep -E "[.:]${port}[[:space:]].*LISTEN" >/dev/null
    fi
    return
  fi
  if [ "$proto" = "udp" ]; then
    ss -lun 2>/dev/null | grep ":$port " >/dev/null
  else
    ss -ltn 2>/dev/null | grep ":$port " >/dev/null
  fi
}

# macOS ping wants -t (overall timeout in seconds); Linux uses -W (per-packet,
# also seconds). Neither platform has GNU timeout.
ping_ok() {
  local host="$1"
  if is_macos; then
    ping -c 1 -t 2 "$host" >/dev/null 2>&1
  else
    ping -c 1 -W 1 "$host" >/dev/null 2>&1
  fi
}

# Root-created state files must stay writable by the user who runs unlock/clean
# later, otherwise the queued-task marker cannot be written.
own_state_for_user() {
  local user="${SUDO_USER:-}"
  [ -n "$user" ] && [ "$user" != "root" ] || return 0
  [ -d "$STATE_DIR" ] || return 0
  chown -R "$user" "$STATE_DIR" 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# Post-clean homescreen filtering and Jio Installer setup
# ---------------------------------------------------------------------------

HOME_KEEP_APPS=(
  com.netflix.ninja
  com.cxinventor.file.explorer
  app.netmirror.newtv
  io.gh.reisxd.tizentube.cobalt
  com.android.tv.settings
)

# Hide every launchable app from CleanYourTV's homescreen (without uninstalling
# anything) except HOME_KEEP_APPS. Uses CleanYourTV's ThemeProvider config.json.
apply_clean_home_apps() {
  local target="$1" py tmp_cfg pkg row keep_csv="" hidden_csv="" dock_csv=""
  py="$(py_bin)"
  for pkg in "${HOME_KEEP_APPS[@]}"; do
    keep_csv="${keep_csv:+$keep_csv,}$pkg"
    if box_shell "$target" "pm path $pkg" 2>/dev/null | grep -q '^package:'; then
      dock_csv="${dock_csv:+$dock_csv,}$pkg"
    fi
  done

  hidden_csv="$({
    box_shell "$target" 'cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LEANBACK_LAUNCHER' 2>/dev/null || true
    box_shell "$target" 'cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER' 2>/dev/null || true
    if box_shell "$target" 'pm path io.github.v0idspace.jioinstaller' 2>/dev/null | grep -q '^package:'; then
      printf 'io.github.v0idspace.jioinstaller/.LauncherAlias\n'
    fi
  } | tr -d '\r' | sed -n 's|^[[:space:]]*\([A-Za-z0-9._]*\)/.*|\1|p' | sort -u | while IFS= read -r row; do
    [ -n "$row" ] || continue
    [ "$row" = "com.gathin.tvhome" ] && continue
    case ",$keep_csv," in
      *",$row,"*) continue ;;
    esac
    printf '%s\n' "$row"
  done | paste -sd, -)"

  tmp_cfg="$(mktemp)"
  local tmp_cfg_py="$tmp_cfg"
  command -v cygpath >/dev/null 2>&1 && tmp_cfg_py="$(cygpath -w "$tmp_cfg")"
  "$py" - "$LAUNCHER_DIR/config.json" "$tmp_cfg_py" "$dock_csv" "$hidden_csv" <<'PY'
import json, sys
src, dst, dock_raw, hidden_raw = sys.argv[1:5]
try:
    with open(src, encoding="utf-8") as f:
        cfg = json.load(f)
except Exception:
    cfg = {}
cfg["app_library"] = True
cfg["tile_menu"] = True
cfg["fill_dock"] = False
cfg["dock_apps"] = [x for x in dock_raw.split(",") if x]
cfg["hidden_apps"] = [x for x in hidden_raw.split(",") if x]
with open(dst, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
PY

  info "Hiding extra homescreen apps (keeping pinned apps, nothing uninstalled)"
  if ! MSYS_NO_PATHCONV=1 adb -s "$target" push "$tmp_cfg_py" /data/local/tmp/jio-stb-config.json >/dev/null; then
    rm -f "$tmp_cfg"
    warn "Could not push CleanYourTV config.json for homescreen filtering."
    return 1
  fi
  rm -f "$tmp_cfg"
  box_shell "$target" 'content write --uri content://com.gathin.tvhome.theme/config.json < /data/local/tmp/jio-stb-config.json' >/dev/null || true
  local revision cfg_check
  revision="$(date +%s)"
  box_shell "$target" "echo $revision | content write --uri content://com.gathin.tvhome.theme/theme_revision" >/dev/null || true
  box_shell "$target" 'rm -f /data/local/tmp/jio-stb-config.json' >/dev/null 2>&1 || true
  cfg_check="$(box_shell "$target" 'content read --uri content://com.gathin.tvhome.theme/config.json' 2>/dev/null | tr -d ' \t\r\n' || true)"
  if ! printf '%s' "$cfg_check" | grep -q '"hidden_apps"' || ! printf '%s' "$cfg_check" | grep -q '"dock_apps"'; then
    warn "CleanYourTV ThemeProvider did not save hidden_apps/dock_apps."
    return 1
  fi
  box_shell "$target" 'am force-stop com.gathin.tvhome' >/dev/null 2>&1 || true
  # Android clears a package's accessibility services on force-stop, so
  # re-bind HomeKeyService + InputKeyService right after reloading config.json.
  bind_clean_home_accessibility "$target"
  box_shell "$target" 'settings put secure accessibility_enabled 1' >/dev/null 2>&1 || true
  box_shell "$target" 'am start -W -n com.gathin.tvhome/.MainActivity' >/dev/null 2>&1 || true
  ok "Homescreen keeps: ${dock_csv//,/, }"
}

_ui_tap_match() {
  local target="$1" mode="$2" py tmp_xml coords
  py="$(py_bin)"
  tmp_xml="$(mktemp)"
  box_shell "$target" 'uiautomator dump /sdcard/jio-stb-ui.xml' >/dev/null 2>&1 || true
  if ! adb -s "$target" pull /sdcard/jio-stb-ui.xml "$tmp_xml" >/dev/null 2>&1; then
    box_shell "$target" 'rm -f /sdcard/jio-stb-ui.xml' >/dev/null 2>&1 || true
    rm -f "$tmp_xml"
    return 1
  fi
  box_shell "$target" 'rm -f /sdcard/jio-stb-ui.xml' >/dev/null 2>&1 || true
  coords="$("$py" - "$tmp_xml" "$mode" "${3:-}" <<'PY'
import re, sys, xml.etree.ElementTree as ET
path, mode = sys.argv[1:3]
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(1)
nodes = list(root.iter("node"))
def center(n):
    m = re.match(r"^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$", n.attrib.get("bounds", ""))
    if not m:
        return None
    x1, y1, x2, y2 = map(int, m.groups())
    return f"{(x1 + x2) // 2} {(y1 + y2) // 2}"
all_txt = " ".join(f"{n.attrib.get('text','')} {n.attrib.get('content-desc','')}" for n in nodes)
if mode == "connected":
    if re.search(r"\bConnected\b", all_txt, re.I) and not re.search(r"Allow USB debugging", all_txt, re.I):
        print("CONNECTED")
    sys.exit(0)
if mode == "always_allow_cb":
    for n in nodes:
        t = f"{n.attrib.get('text','')} {n.attrib.get('content-desc','')}"
        if re.search(r"Always allow", t, re.I) and n.attrib.get("checked") != "true":
            c = center(n)
            if c:
                print(c)
                sys.exit(0)
    sys.exit(1)
if mode == "allow_btn":
    for n in nodes:
        if n.attrib.get("clickable") == "true" and re.match(r"^(allow|ok)$", n.attrib.get("text", ""), re.I):
            c = center(n)
            if c:
                print(c)
                sys.exit(0)
    sys.exit(1)
if mode == "jio_installer_item":
    for n in nodes:
        if re.search(r"Jio\s*Installer", n.attrib.get("text", ""), re.I):
            c = center(n)
            if c:
                print(c)
                sys.exit(0)
    sys.exit(1)
if mode == "exact_text":
    target_text = sys.argv[3] if len(sys.argv) > 3 else ""
    for n in nodes:
        if n.attrib.get("text", "") == target_text:
            c = center(n)
            if c:
                print(c)
                sys.exit(0)
    sys.exit(1)
if mode == "second_pkg_installer":
    matches = [n for n in nodes if n.attrib.get("text", "") == "Package installer"]
    if len(matches) >= 2:
        c = center(matches[1])
        if c:
            print(c)
            sys.exit(0)
    sys.exit(1)
if mode == "cx_jio_open":
    if re.search(r"io\.github\.v0idspace\.jioinstaller|Jio Installer", all_txt, re.I):
        print("CONNECTED")
    sys.exit(0)
if mode == "always_btn":
    for n in nodes:
        if (n.attrib.get("clickable") == "true" and re.match(r"^always$", n.attrib.get("text", ""), re.I)) or n.attrib.get("resource-id") == "android:id/button1":
            if re.match(r"^always$", n.attrib.get("text", ""), re.I):
                c = center(n)
                if c:
                    print(c)
                    sys.exit(0)
    sys.exit(1)
PY
)"
  rm -f "$tmp_xml"
  [ -n "$coords" ] || return 1
  if [ "$coords" = "CONNECTED" ]; then
    printf 'CONNECTED\n'
    return 0
  fi
  box_shell "$target" "input tap $coords" >/dev/null 2>&1 || true
  return 0
}

# Launch Jio Installer, accept its local ADB prompt ("Always allow"), and set
# it as the default APK installer when Android exposes the chooser.
setup_jio_installer() {
  local target="$1" i authorized=0 connected=0 resolved picked=0
  if ! box_shell "$target" 'pm path io.github.v0idspace.jioinstaller' 2>/dev/null | grep -q '^package:'; then
    return 0
  fi

  info "Enabling Jio Installer (local ADB authorization)"
  box_shell "$target" 'am start -W -n io.github.v0idspace.jioinstaller/.ui.StatusActivity' >/dev/null 2>&1 || true
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 2
    if [ "$(_ui_tap_match "$target" connected || true)" = "CONNECTED" ]; then
      connected=1
      break
    fi
    _ui_tap_match "$target" always_allow_cb >/dev/null 2>&1 || true
    if _ui_tap_match "$target" allow_btn >/dev/null 2>&1; then
      authorized=1
      sleep 2
    fi
  done
  if [ "$connected" -eq 1 ]; then
    ok "Jio Installer enabled and connected to local ADB"
  elif [ "$authorized" -eq 1 ]; then
    ok "Jio Installer ADB prompt accepted (check status on first APK install)"
  else
    warn "Could not auto-accept Jio Installer's USB debugging prompt; open Jio Installer once on the TV, tick 'Always allow' and press Allow."
  fi

  info "Setting Jio Installer as default APK installer in Cx File Explorer"
  local seed_apk cx_picked=0
  seed_apk="$(apps_dir)/jio-installer-v1.0.0.apk"
  if box_shell "$target" 'pm path com.cxinventor.file.explorer' 2>/dev/null | grep -q '^package:' && [ -f "$seed_apk" ]; then
    adb -s "$target" push "$seed_apk" /sdcard/Download/jio-installer-default.apk >/dev/null 2>&1 || true
    box_shell "$target" 'am force-stop com.cxinventor.file.explorer' >/dev/null 2>&1 || true
    box_shell "$target" 'am start -W -n com.cxinventor.file.explorer/com.alphainventor.filemanager.activity.MainActivity' >/dev/null 2>&1 || true
    sleep 2
    if _ui_tap_match "$target" exact_text Downloads >/dev/null 2>&1; then
      sleep 1
    elif _ui_tap_match "$target" exact_text "Main storage" >/dev/null 2>&1; then
      sleep 1
      _ui_tap_match "$target" exact_text Download >/dev/null 2>&1 || true
      sleep 1
    fi
    if _ui_tap_match "$target" exact_text jio-installer-default.apk >/dev/null 2>&1; then
      sleep 1
      if _ui_tap_match "$target" second_pkg_installer >/dev/null 2>&1; then
        sleep 1
        if _ui_tap_match "$target" always_btn >/dev/null 2>&1; then
          cx_picked=1
          sleep 1
        fi
      elif [ "$(_ui_tap_match "$target" cx_jio_open || true)" = "CONNECTED" ]; then
        cx_picked=1
      fi
    fi
    box_shell "$target" 'input keyevent KEYCODE_BACK' >/dev/null 2>&1 || true
    box_shell "$target" 'rm -f /sdcard/Download/jio-installer-default.apk' >/dev/null 2>&1 || true
    if [ "$cx_picked" -eq 1 ]; then
      ok "Cx File Explorer APK default set to Jio Installer (Always)"
    else
      warn "Could not auto-select Jio Installer in Cx File Explorer; open any APK, pick the second 'Package installer' (green icon) and tap 'ALWAYS'."
    fi
  fi

  info "Setting Jio Installer as system-wide default APK installer"
  # Use content:// (not file://): Android's package installer only matches
  # content://, so file:// falsely looks like Jio Installer is already default.
  resolved="$(box_shell "$target" 'cmd package resolve-activity --brief -a android.intent.action.VIEW -d content://com.example/test.apk -t application/vnd.android.package-archive' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
  if printf '%s' "$resolved" | grep -q '^io\.github\.v0idspace\.jioinstaller/'; then
    ok "Jio Installer is already the default APK installer"
  else
    box_shell "$target" 'am start -a android.intent.action.VIEW -d content://com.example/test.apk -t application/vnd.android.package-archive' >/dev/null 2>&1 || true
    for i in 1 2 3 4 5 6; do
      sleep 1
      if _ui_tap_match "$target" jio_installer_item >/dev/null 2>&1; then
        sleep 1
        if _ui_tap_match "$target" always_btn >/dev/null 2>&1; then
          picked=1
          break
        fi
      elif _ui_tap_match "$target" always_btn >/dev/null 2>&1; then
        picked=1
        break
      fi
    done
    # Allow Android time to flush package-restrictions.xml before rebooting.
    sleep 3
    resolved="$(box_shell "$target" 'cmd package resolve-activity --brief -a android.intent.action.VIEW -d content://com.example/test.apk -t application/vnd.android.package-archive' 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
    if printf '%s' "$resolved" | grep -q '^io\.github\.v0idspace\.jioinstaller/'; then
      ok "Jio Installer set as default APK installer"
    elif [ "$picked" -eq 1 ]; then
      ok "Selected Jio Installer as default (confirm once on first APK if prompted)"
    else
      warn "Android did not auto-bind the APK handler; on your first APK in Cx File Explorer, pick 'Jio Installer' -> 'Always'."
    fi
  fi
  box_shell "$target" 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' >/dev/null 2>&1 || true
}

if is_macos; then
  # shellcheck source=scripts/macos.sh
  . "$LIB_DIR/macos.sh"
fi
