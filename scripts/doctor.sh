#!/usr/bin/env bash
# Read-only health check for the whole unlock chain. Safe to run any time.
#
#   bash scripts/doctor.sh            human-readable report
#   bash scripts/doctor.sh --brief    stable KEY=VALUE lines for an agent
#
# Exit code is 0 when nothing failed, 1 otherwise. An agent should follow
# NEXT_ACTION, not the exit code.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
set +e

BRIEF=0
case "${1:-}" in
  --brief) BRIEF=1 ;;
  -h|--help)
    awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"
    exit 0 ;;
  "") ;;
  *) die "Unknown argument: $1 (use --brief)" ;;
esac

PASS=0; WARN=0; FAIL=0
ROWS=()
# Absolute entry point, so every NEXT_COMMAND works from any directory.
ENTRY="$(printf '%q' "$REPO_ROOT/scripts/stb.sh")"
record() { ROWS+=("$1|$2"); }
pass() { PASS=$((PASS+1)); record PASS "$1"; [ "$BRIEF" -eq 0 ] && printf '  \033[1;32mPASS\033[0m  %s\n' "$1"; return 0; }
warn() { WARN=$((WARN+1)); record WARN "$1"; [ "$BRIEF" -eq 0 ] && printf '  \033[1;33mWARN\033[0m  %s\n' "$1"; return 0; }
fail() { FAIL=$((FAIL+1)); record FAIL "$1"; [ "$BRIEF" -eq 0 ] && printf '  \033[1;31mFAIL\033[0m  %s\n' "$1"; return 0; }
section() { [ "$BRIEF" -eq 0 ] && { echo; echo "$1"; }; }

if [ "$BRIEF" -eq 0 ]; then
  echo
  echo "Jio STB doctor"
  echo "=============="
fi

# ---------------------------------------------------------------------------
# Tools
# ---------------------------------------------------------------------------
section "Tools"

HAVE_DOCKER=no; command -v docker >/dev/null 2>&1 && HAVE_DOCKER=yes
HAVE_ADB=no;    command -v adb >/dev/null 2>&1 && HAVE_ADB=yes
HAVE_CURL=no;   command -v curl >/dev/null 2>&1 && HAVE_CURL=yes
HAVE_COMPOSE=no; [ -n "$(compose_cmd)" ] && HAVE_COMPOSE=yes
PY="$(py_bin)"
HAVE_PYCRYPTO=no; "$PY" -c 'import Crypto.Cipher.AES' >/dev/null 2>&1 && HAVE_PYCRYPTO=yes

[ "$HAVE_DOCKER" = yes ] && pass "docker" || fail "docker missing"
[ "$HAVE_ADB" = yes ] && pass "adb" || fail "adb missing"
[ "$HAVE_CURL" = yes ] && pass "curl" || fail "curl missing"
if is_macos; then
  HAVE_NET=no; command -v networksetup >/dev/null 2>&1 && HAVE_NET=yes
  [ "$HAVE_NET" = yes ] && pass "networksetup" || fail "networksetup missing"
else
  HAVE_NET=no; command -v nmcli >/dev/null 2>&1 && HAVE_NET=yes
  [ "$HAVE_NET" = yes ] && pass "nmcli" || fail "nmcli missing"
fi
[ "$HAVE_COMPOSE" = yes ] && pass "docker compose" || fail "docker compose plugin missing"
[ "$HAVE_PYCRYPTO" = yes ] && pass "pycryptodome ($PY)" || fail "pycryptodome missing for $PY"

# ---------------------------------------------------------------------------
# Docker
# ---------------------------------------------------------------------------
section "Docker"

DOCKER_UP=no
if docker_daemon_up; then
  DOCKER_UP=yes
  pass "daemon reachable"
  for name in genieacs genieacs-mongo; do
    if docker_run ps --format '{{.Names}}' 2>/dev/null | grep -x "$name" >/dev/null; then
      pass "container $name running"
    else
      warn "container $name not running"
    fi
  done
else
  if is_macos; then
    warn "daemon not reachable (start Docker Desktop or colima)"
  else
    warn "daemon not reachable without sudo (or Docker is stopped)"
  fi
fi

# ---------------------------------------------------------------------------
# Direct cable
# ---------------------------------------------------------------------------
section "Direct cable"

IFACE="${IFACE:-$(wired_iface)}"
LAB_ADDRESS=missing
PROFILE=missing
DEFAULT_ROUTE=no
UFW_RULE=missing

if [ -n "$IFACE" ]; then
  pass "wired interface $IFACE"
  if has_address "$IFACE" "$LAPTOP_IP"; then
    LAB_ADDRESS=present
    pass "$LAPTOP_IP/24 on $IFACE"
  else
    warn "$IFACE does not have $LAPTOP_IP/24 (run setup)"
  fi
  if carries_default_route "$IFACE"; then
    DEFAULT_ROUTE=yes
    warn "$IFACE carries your default route - run the image pull before switching"
  fi
else
  fail "no wired Ethernet interface"
fi

if is_macos; then
  SVC="$(mac_iface_service "${IFACE:-}" 2>/dev/null || true)"
  if [ -f "$STATE_DIR/macos-service" ] && [ -n "$SVC" ]; then
    PROFILE=present
    pass "service '$SVC' prepared"
  else
    warn "service for $IFACE not prepared (run setup)"
  fi

  if mac_firewall_enabled; then
    FW_APP="$(cat "$STATE_DIR/macos-firewall-app" 2>/dev/null || true)"
    [ -n "$FW_APP" ] || FW_APP="$STATE_DIR/venv/bin/python3"
    if mac_firewall_allows "$FW_APP"; then
      UFW_RULE=present
      pass "macOS firewall allows the Python helper"
    else
      warn "macOS firewall is on and does not allow the Python helper"
    fi
  else
    UFW_RULE=inactive
    pass "macOS firewall inactive"
  fi
else
  if nmcli -t -f NAME connection show 2>/dev/null | grep -xF "$DIRECT_CON" >/dev/null; then
    PROFILE=present
    pass "profile $DIRECT_CON exists"
  else
    warn "profile $DIRECT_CON missing (run setup)"
  fi

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep "Status: active" >/dev/null; then
    if [ -n "$IFACE" ] && ufw status 2>/dev/null | grep "on $IFACE" >/dev/null; then
      UFW_RULE=present
      pass "ufw allows $IFACE"
    else
      warn "ufw is active and has no rule for $IFACE"
    fi
  else
    UFW_RULE=inactive
    pass "ufw inactive or not installed"
  fi
fi

# ---------------------------------------------------------------------------
# Local server
# ---------------------------------------------------------------------------
section "Local server"

NBI=down;  curl -s -o /dev/null --max-time 2 "$NBI_URL/devices/" 2>/dev/null && NBI=up
TLS=down;  port_listening tcp 8443 && TLS=up
DHCP=down; port_listening udp 67 && DHCP=up
HELPER=down; pgrep -f eth_server.py >/dev/null 2>&1 && HELPER=up

[ "$NBI" = up ] && pass "NBI reachable at $NBI_URL" || warn "NBI not reachable (run start)"
[ "$TLS" = up ] && pass "TLS front-end on :8443" || warn "TLS front-end not listening"
[ "$DHCP" = up ] && pass "DHCP on :67" || warn "DHCP helper not listening"
[ "$HELPER" = up ] && pass "eth_server.py running" || warn "eth_server.py not running"

# ---------------------------------------------------------------------------
# Box
# ---------------------------------------------------------------------------
section "Box"

BOX_REACHABLE=no
ADB_PORT=closed
ADB_DEVICE=no
MODEL=""
CLEAN_HOME=no

# `unlock --queue` leaves a timestamp here; the task only runs at the next boot.
UNLOCK_QUEUED=no
if [ -f "$STATE_DIR/unlock-queued" ]; then
  queued_at="$(cat "$STATE_DIR/unlock-queued" 2>/dev/null || echo 0)"
  case "$queued_at" in
    ''|*[!0-9]*) queued_at=0 ;;
  esac
  if [ $(( $(date +%s) - queued_at )) -lt 3600 ]; then
    UNLOCK_QUEUED=yes
  else
    rm -f "$STATE_DIR/unlock-queued"
  fi
fi

if ping_ok "$STB_IP"; then
  BOX_REACHABLE=yes
  pass "$STB_IP answers ping"
  if wait_for_port "$STB_IP" 5555 1; then
    ADB_PORT=open
    pass "ADB port 5555 open"
  else
    warn "ADB port 5555 closed (run unlock)"
  fi
else
  warn "$STB_IP not reachable (cable plugged in? box power-cycled?)"
fi

if [ "$HAVE_ADB" = yes ]; then
  TARGET="$STB_IP:5555"
  state="$(adb devices 2>/dev/null | awk -v t="$TARGET" '$1==t {print $2; exit}')"
  if [ "$state" = "device" ]; then
    ADB_DEVICE=yes
    pass "adb has an authorised device at $TARGET"
    MODEL="$(box_shell "$TARGET" getprop ro.product.model 2>/dev/null | tr -d '\r')"
    build="$(box_shell "$TARGET" getprop ro.build.display.id 2>/dev/null | tr -d '\r')"
    [ -n "$MODEL" ] && pass "model $MODEL ($build)"
    if box_shell "$TARGET" pm path com.gathin.tvhome >/dev/null 2>&1; then
      home="$(box_shell "$TARGET" 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME' 2>/dev/null | tail -1 | tr -d '\r')"
      if printf '%s' "$home" | grep 'com.gathin.tvhome' >/dev/null; then
        CLEAN_HOME=yes
        pass "clean home is the default launcher"
      else
        warn "CleanYourTV installed but not the default home"
      fi
    else
      warn "clean home not installed yet (run clean)"
    fi
  elif [ -n "$state" ]; then
    warn "adb sees $TARGET as '$state' (accept the prompt on the TV)"
    ADB_DEVICE="$state"
  else
    warn "adb has no transport to $TARGET"
  fi
fi

# ADB is already attached, so any unlock marker left from an earlier attempt is
# stale; clear it instead of claiming a task is still queued.
if [ "$ADB_DEVICE" = yes ]; then
  if [ "$UNLOCK_QUEUED" = yes ]; then
    UNLOCK_QUEUED=no
    rm -f "$STATE_DIR/unlock-queued"
  fi
elif [ "$UNLOCK_QUEUED" = yes ]; then
  pass "ADB task is queued, waiting for the box to boot"
fi

# ---------------------------------------------------------------------------
# Next action
# ---------------------------------------------------------------------------
NEXT_ACTION=""; NEXT_COMMAND=""; NEXT_INSTRUCTION=""

if [ -z "$IFACE" ]; then
  NEXT_ACTION=adapter
  NEXT_INSTRUCTION="Plug an Ethernet cable or USB adapter into the laptop, then plug the other end into the box's LAN port."
elif [ "$HAVE_DOCKER" = no ] || [ "$HAVE_ADB" = no ] || [ "$HAVE_COMPOSE" = no ] || [ "$HAVE_PYCRYPTO" = no ] || [ "$HAVE_CURL" = no ]; then
  NEXT_ACTION=setup
  NEXT_COMMAND="sudo bash $ENTRY setup"
  NEXT_INSTRUCTION="Install the missing tools and set up the direct cable."
elif [ "$HAVE_NET" = no ]; then
  NEXT_ACTION=setup
  NEXT_COMMAND="sudo bash $ENTRY setup"
  if is_macos; then
    NEXT_INSTRUCTION="networksetup is missing (it ships with macOS). Re-run setup."
  else
    NEXT_INSTRUCTION="NetworkManager (nmcli) is required for the direct cable and is missing. Install NetworkManager, then run setup."
  fi
elif [ "$LAB_ADDRESS" = missing ] || [ "$PROFILE" = missing ] || { [ "$UFW_RULE" = missing ]; }; then
  NEXT_ACTION=setup
  NEXT_COMMAND="sudo bash $ENTRY setup"
  NEXT_INSTRUCTION="Prepare the laptop: Docker images, firewall, and 192.168.10.1 on the cable port."
elif [ "$NBI" = down ]; then
  NEXT_ACTION=start
  NEXT_COMMAND="sudo bash $ENTRY start"
  NEXT_INSTRUCTION="Start the local ACS server."
elif [ "$BOX_REACHABLE" = no ]; then
  NEXT_ACTION=power_cycle
  NEXT_INSTRUCTION="Make sure the cable is in the box's LAN port, then unplug the box's power, wait 5 seconds, and plug it back in."
elif [ "$ADB_PORT" = closed ] && [ "$UNLOCK_QUEUED" = yes ]; then
  NEXT_ACTION=unlock_wait
  NEXT_COMMAND="bash $ENTRY unlock --wait-only"
  NEXT_INSTRUCTION="The ADB task is queued. Cold-boot the box now: unplug its power, wait 5 seconds, plug it back in. Then run the wait step."
elif [ "$ADB_PORT" = closed ]; then
  NEXT_ACTION=unlock
  NEXT_COMMAND="bash $ENTRY unlock --queue"
  NEXT_INSTRUCTION="Queue the ADB task and reboot the box when asked."
elif [ "$ADB_DEVICE" = unauthorized ]; then
  NEXT_ACTION=accept_adb
  NEXT_INSTRUCTION="On the TV, tick 'Always allow' and press Allow with the remote."
elif [ "$ADB_PORT" = open ] && [ "$ADB_DEVICE" != yes ]; then
  # Port is open (the ADB task already ran) but this laptop has no transport.
  # Nothing would ever show the dialog until we actually connect.
  NEXT_ACTION=connect
  NEXT_COMMAND="bash $ENTRY unlock --wait-only"
  NEXT_INSTRUCTION="ADB is open on the box but this laptop is not attached. Run the connect step; if the TV asks, tick 'Always allow' and press Allow."
elif [ "$CLEAN_HOME" = no ]; then
  NEXT_ACTION=clean
  NEXT_COMMAND="bash $ENTRY clean $STB_IP:5555"
  NEXT_INSTRUCTION="Back up the box, install CleanYourTV v3.6.0, uninstall Jio/OTT packages, set stock Settings, AdGuard DNS and sleep-off, install optional apps, reboot and verify."
else
  NEXT_ACTION="done"
  NEXT_INSTRUCTION="The box is cleaned. Run verify if needed, then cleanup and move the cable back to the router."
fi

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------
if [ "$BRIEF" -eq 1 ]; then
  printf 'PLATFORM=%s\n' "$PLATFORM"
  for row in ${ROWS[@]+"${ROWS[@]}"}; do
    printf 'CHECK %s %s\n' "${row%%|*}" "${row#*|}"
  done
  printf 'SUMMARY pass=%d warn=%d fail=%d\n' "$PASS" "$WARN" "$FAIL"
  printf 'IFACE=%s\n' "$IFACE"
  printf 'LAB_ADDRESS=%s\n' "$LAB_ADDRESS"
  printf 'PROFILE=%s\n' "$PROFILE"
  printf 'DEFAULT_ROUTE=%s\n' "$DEFAULT_ROUTE"
  printf 'DOCKER=%s\n' "$( [ "$DOCKER_UP" = yes ] && echo up || echo down )"
  printf 'NBI=%s\n' "$NBI"
  printf 'BOX_REACHABLE=%s\n' "$BOX_REACHABLE"
  printf 'ADB_PORT=%s\n' "$ADB_PORT"
  printf 'ADB_DEVICE=%s\n' "$ADB_DEVICE"
  printf 'UNLOCK_QUEUED=%s\n' "$UNLOCK_QUEUED"
  printf 'MODEL=%s\n' "${MODEL:-unknown}"
  printf 'CLEAN_HOME=%s\n' "$CLEAN_HOME"
  printf 'NEXT_ACTION=%s\n' "$NEXT_ACTION"
  printf 'NEXT_COMMAND=%s\n' "$NEXT_COMMAND"
  printf 'NEXT_INSTRUCTION=%s\n' "$NEXT_INSTRUCTION"
  [ "$FAIL" -eq 0 ] && exit 0 || exit 1
fi

echo
echo "----------------------------------------------"
printf '  %d pass, %d warn, %d fail\n' "$PASS" "$WARN" "$FAIL"
echo
echo "Next step"
case "$NEXT_ACTION" in
  setup|start|unlock|connect|clean) echo "  $NEXT_COMMAND" ;;
  *) echo "  $NEXT_INSTRUCTION" ;;
esac
echo

[ "$FAIL" -eq 0 ] && exit 0 || exit 1
