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

# adb may keep a stale "offline" transport for an address we already know.
adb_connect() {
  local target="$1"
  adb disconnect "$target" >/dev/null 2>&1 || true
  adb connect "$target" >/dev/null 2>&1 || true
  sleep 1
  adb devices -l | awk -v t="$target" '$1==t {print $2}'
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

if is_macos; then
  # shellcheck source=scripts/macos.sh
  . "$LIB_DIR/macos.sh"
fi
