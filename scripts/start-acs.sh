#!/usr/bin/env bash
# Start the local fake ACS: GenieACS + DHCP/DNS helper + TLS front-end.
#
#   sudo bash scripts/start-acs.sh
#
# The box talks to this instead of Jio's server while it boots over the cable.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_root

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

info "Restarting the DHCP/DNS/TLS helper"
stop_helpers
sleep 1
: > "$GUIDE_DIR/tls/pass_front.log"

cd "$GUIDE_DIR"
umask 022
PY="$(py_bin)"
nohup "$PY" -X utf8 -u eth_server.py > eth_server.log 2>&1 &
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
