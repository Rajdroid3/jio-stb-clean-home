#!/usr/bin/env bash
# Start the local fake ACS: GenieACS + DHCP/DNS helper + TLS front-end.
#
#   sudo bash scripts/start-acs.sh [--jhs]
#
# --jhs serves the forged eMudhra chain for JHS-series boxes (JioOS 2.0),
# which reject the default acs_chain.pem.
#
# The box talks to this instead of Jio's server while it boots over the cable.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_root

JHS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --jhs) JHS=1; shift ;;
    -h|--help) usage_block "$0"; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

IFACE="${IFACE:-}"
if [ -z "$IFACE" ]; then
  IFACE="$(wired_iface)" || die "No wired Ethernet interface found."
fi

has_address "$IFACE" "$LAPTOP_IP" \
  || die "$IFACE does not have $LAPTOP_IP/24 yet. Run: sudo bash scripts/stb.sh setup"

if is_macos && pgrep -x bootpd >/dev/null 2>&1; then
  warn "macOS Internet Sharing (bootpd) is running and will answer DHCP instead of this helper."
  warn "Turn Internet Sharing off in System Settings > General > Sharing, then re-run."
fi

info "Starting GenieACS + MongoDB"
compose_run -f "$COMPOSE_FILE" up -d

info "Installing 1-boot USBDebugging preset in GenieACS"
PY="$(py_bin)"
preset_ok=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if "$PY" "$REPO_ROOT/scripts/acs.py" ensure-preset --url "$NBI_URL" >/dev/null 2>&1; then
    preset_ok=1
    break
  fi
  sleep 1
done
if [ "$preset_ok" -eq 1 ]; then
  # Restart genieacs so genieacs-cwmp loads the new preset immediately
  # instead of waiting for its cache TTL on Boot #1.
  docker_run restart genieacs >/dev/null 2>&1 || true
  sleep 3
  ok "1-boot USBDebugging preset ready (first cold boot unlocks ADB)"
else
  warn "Could not install 1-boot preset; unlock will queue the task on boot #2 as fallback."
fi

TLS_CERT_PATH=""
if [ "$JHS" -eq 1 ]; then
  info "Preparing the forged eMudhra TLS chain for JHS-series boxes"
  TLS_CERT_PATH="$STATE_DIR/jhs-forged-chain.pem"
  mkdir -p "$STATE_DIR"
  PY="$(py_bin)"
  if ! "$PY" -c 'import cryptography' >/dev/null 2>&1; then
    "$PY" -m pip install --user --quiet cryptography >/dev/null 2>&1 || true
  fi
  "$PY" -c 'import cryptography' >/dev/null 2>&1 \
    || die "The JHS chain needs Python 'cryptography'. Run: $PY -m pip install --user cryptography"
  "$PY" "$REPO_ROOT/scripts/forge-emudhra-chain.py" --out "$TLS_CERT_PATH" --reuse-valid \
    || die "Could not mint the JHS TLS chain (needs internet once to fetch the intermediate)."
  ok "JHS TLS chain ready"
  date +%s > "$STATE_DIR/jhs-mode"
else
  rm -f "$STATE_DIR/jhs-mode"
fi

info "Restarting the DHCP/DNS/TLS helper"
stop_helpers
sleep 1
: > "$GUIDE_DIR/tls/pass_front.log"

cd "$GUIDE_DIR"
umask 022
PY="$(py_bin)"
if [ -n "$TLS_CERT_PATH" ]; then
  TLS_CERT="$TLS_CERT_PATH" nohup "$PY" -X utf8 -u eth_server.py > eth_server.log 2>&1 &
else
  nohup "$PY" -X utf8 -u eth_server.py > eth_server.log 2>&1 &
fi
echo $! > eth_server.pid
sleep 3

echo
tail -n 25 eth_server.log || true
echo
echo "Stack is up."
echo "  logs:  tail -f '$GUIDE_DIR/eth_server.log'"
echo "         tail -f '$GUIDE_DIR/tls/pass_front.log'"
echo "  next:  cold-boot the box (unplug power, wait 5 s, plug back in)"
echo "         then: bash scripts/unlock-adb.sh"
