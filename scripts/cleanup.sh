#!/usr/bin/env bash
# Full teardown: stop the stack and give the laptop's wired port back to normal.
#
#   sudo bash scripts/cleanup.sh
set -euo pipefail
source "$(dirname "$0")/lib.sh"
require_root

info "Stopping helper and containers"
stop_stack 2>/dev/null || true

if is_macos; then
  info "Restoring the macOS firewall and network service"
  mac_cleanup_network
  rm -f "$STATE_DIR/previous-conn"
  rm -f "$STATE_DIR/unlock-queued" "$STATE_DIR/jhs-mode"
  echo
  echo "Done. You can unplug the cable and move it back to the router."
  exit 0
fi

info "Removing the temporary firewall rule"
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep "Status: active" >/dev/null; then
  IFACE="$(wired_iface || true)"
  [ -n "$IFACE" ] && ufw delete allow in on "$IFACE" >/dev/null 2>&1 || true
fi

info "Restoring normal wired networking"
IFACE="${IFACE:-$(wired_iface || true)}"
PREV="$(cat "$STATE_DIR/previous-conn" 2>/dev/null || true)"
if nmcli -t -f NAME connection show | grep -xF "$DIRECT_CON" >/dev/null; then
  nmcli connection delete "$DIRECT_CON" >/dev/null 2>&1 || true
fi
if [ -n "$PREV" ] && nmcli -t -f NAME connection show | grep -xF "$PREV" >/dev/null; then
  nmcli connection up "$PREV" >/dev/null 2>&1 || true
  ok "Re-activated '$PREV'"
elif [ -n "$IFACE" ]; then
  nmcli device connect "$IFACE" >/dev/null 2>&1 || true
  ok "Asked NetworkManager to reconnect $IFACE"
fi

rm -f "$STATE_DIR/previous-conn"
rm -f "$STATE_DIR/unlock-queued" "$STATE_DIR/jhs-mode"
echo
echo "Done. You can unplug the cable and move it back to the router."
