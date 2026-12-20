#!/usr/bin/env bash
# Queue the ADB-enable task and wait for the box to pick it up.
#
#   bash scripts/unlock-adb.sh [--device DEVICE_ID] [--stb-ip 192.168.10.2] [--wait 360]
#   bash scripts/unlock-adb.sh --queue    queue the task, then stop and tell you to reboot
#   bash scripts/unlock-adb.sh --queue --jhs  also extend USB.DebugValidityDate (JHS boxes)
#   bash scripts/unlock-adb.sh --wait-only  skip queueing, just wait for port 5555 and connect
#
# Run this while the box is on the direct cable and the ACS stack is up.
# It queues ONE task (USBDebugging=true), clears anything that could fault
# ahead of it, restarts the ACS, then asks you to cold-boot the box.
# On a JHS box whose USB.DebugValidityDate has expired, add --jhs (after asking
# the user) to also queue Device.JioSTB.USB.DebugValidityDate=2037-01-01T00:00:00.000Z.
#
# --queue / --wait-only let an agent split the blocking part: queue, tell the user to
# power-cycle, then wait. They are also safe to run by hand.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

# Absolute entry point for hints the agent follows, so they work from any cwd.
ENTRY="$(printf '%q' "$REPO_ROOT/scripts/stb.sh")"

DEVICE=""
WAIT=360
QUEUE_ONLY=0
WAIT_ONLY=0
JHS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --device) DEVICE="$2"; shift 2 ;;
    --stb-ip) STB_IP="$2"; shift 2 ;;
    --wait)   WAIT="$2"; shift 2 ;;
    --queue|--queue-only) QUEUE_ONLY=1; shift ;;
    --wait-only) WAIT_ONLY=1; shift ;;
    --jhs) JHS=1; shift ;;
    -h|--help)
      usage_block "$0"; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done
[ "$QUEUE_ONLY" -eq 1 ] && [ "$WAIT_ONLY" -eq 1 ] && die "Use --queue or --wait-only, not both."
TARGET="$STB_IP:5555"

# A queued task is only applied at boot. Record that we queued it so `next` can
# tell the agent "wait for the reboot" instead of queueing a second time.
MARKER="$STATE_DIR/unlock-queued"
mark_queued() { mkdir -p "$STATE_DIR"; date +%s >"$MARKER"; }
clear_queued() { rm -f "$MARKER"; }

require_cmd adb

if [ "$WAIT_ONLY" -eq 0 ]; then
  require_cmd curl
  ACS="$REPO_ROOT/scripts/acs.py"
  PY="$(py_bin)"
  "$PY" -c 'import urllib.request' 2>/dev/null \
    || die "No usable Python 3 found. Install python3 and retry."

  curl -s -o /dev/null --max-time 3 "$NBI_URL/devices/" \
    || die "GenieACS is not reachable at $NBI_URL. Start it with: sudo bash scripts/stb.sh start"

  if [ -z "$DEVICE" ]; then
    info "Waiting for the box to check in (up to 2 min)"
    echo "  If it is already on, power-cycle it: unplug the power plug, wait 5 s, plug it back in."
    DEVICE="$("$PY" "$ACS" wait --url "$NBI_URL" --timeout 120)" || {
      echo
      echo "POWER_CYCLE_NOW=1"
      echo "NEXT_INSTRUCTION=No box has checked in yet. Unplug the box's power, wait 5 seconds, plug it back in, then run unlock again."
      die "No box checked in. Is the stack running and the cable in the LAN port?"
    }
  fi
  box_model="$(printf '%s' "$DEVICE" | cut -d- -f2)"
  info "Box: ${box_model:-unknown}"

  info "Clearing queued tasks that could fault ahead of ours"
  "$PY" "$ACS" clear --url "$NBI_URL" --device "$DEVICE"

  if [ "$JHS" -eq 1 ]; then
    info "Queuing Device.JioSTB.USB.USBDebugging=true + Device.JioSTB.USB.DebugValidityDate=2037-01-01T00:00:00.000Z (JHS)"
    "$PY" "$ACS" queue --url "$NBI_URL" --device "$DEVICE" --jhs
  else
    info "Queuing Device.JioSTB.USB.USBDebugging=true"
    "$PY" "$ACS" queue --url "$NBI_URL" --device "$DEVICE"
  fi

  info "Resetting the cached ADB flag so the queued task is delivered"
  if ! reset_usbdebug_cache; then
    warn "Could not reset the GenieACS cache; the task is skipped if the box is already cached as USBDebugging=true."
  fi

  info "Restarting the ACS so it reloads the task queue"
  # The task is in MongoDB, so a failed restart must not abort the unlock: the
  # box still picks it up at boot. stdin is closed so a passwordless-sudo
  # failure cannot hang the agent.
  if ! docker_run restart genieacs >/dev/null 2>&1 </dev/null; then
    warn "Could not restart GenieACS automatically (Docker may need a fresh login). The task is queued and will run at the box's next boot."
  fi
  sleep 6

  if wait_for_port "$STB_IP" 5555 2; then
    ok "ADB is already open"
    echo "ADB_ALREADY_OPEN=1"
    clear_queued
    [ "$QUEUE_ONLY" -eq 1 ] && exit 0
  fi

  if [ "$QUEUE_ONLY" -eq 1 ]; then
    mark_queued
    echo
    echo "POWER_CYCLE_NOW=1"
    echo "NEXT_INSTRUCTION=Unplug the box's power, wait 5 seconds, plug it back in. Then run: bash $ENTRY unlock --wait-only"
    exit 0
  fi
fi

WAS_CLOSED=0
if ! wait_for_port "$STB_IP" 5555 2; then
  WAS_CLOSED=1
  echo
  echo "  ------------------------------------------------------------------"
  echo "   COLD-BOOT THE BOX NOW"
  echo "   Unplug the 12 V power plug (not standby), wait 5 seconds,"
  echo "   plug it back in. The task is applied during boot."
  echo "  ------------------------------------------------------------------"
  echo
fi

info "Waiting up to ${WAIT}s for ADB on $TARGET ..."
if ! wait_for_port "$STB_IP" 5555 "$WAIT"; then
  echo "POWER_CYCLE_NOW=1"
  die "ADB did not open. See README.md#troubleshooting (the box may have missed the Inform)."
fi
ok "Port 5555 is open"
if [ "$WAS_CLOSED" -eq 1 ]; then
  # Give Android TV SystemUI/Home time to finish loading so the
  # 'Allow USB debugging?' dialog is not swallowed during boot.
  info "Waiting 15s for TV home screen to settle before connecting"
  sleep 15
fi

info "Connecting"
state="$(adb_connect "$TARGET" || true)"
if [ "$state" != "device" ]; then
  echo
  echo "  A dialog should be on the TV: 'Allow USB debugging?'"
  echo "  Tick 'Always allow' and press Allow with the remote."
  echo
  echo "ACCEPT_ADB=1"
  i=0
  while [ "$i" -lt 60 ]; do
    sleep 2
    # Hold the TCP connection open while 'unauthorized'; disconnecting every
    # 2 s can dismiss the TV dialog on some firmwares (e.g. 22.1.09).
    state="$(adb_device_state "$TARGET" || true)"
    [ "$state" = "device" ] && break
    if [ -z "$state" ] || [ "$state" = "offline" ]; then
      state="$(adb_connect "$TARGET" || true)"
      [ "$state" = "device" ] && break
    fi
    i=$((i + 1))
  done
fi
[ "$state" = "device" ] || die "Still '$state'. Re-run: bash scripts/stb.sh unlock --wait-only (or: adb kill-server && adb connect $TARGET)"

MODEL="$(box_shell "$TARGET" getprop ro.product.model 2>/dev/null | tr -d '\r')"
BUILD="$(box_shell "$TARGET" getprop ro.build.display.id 2>/dev/null | tr -d '\r')"
ok "ADB connected: $MODEL ($BUILD)"
enable_persistent_adb "$TARGET" \
  || die "Could not store persistent Developer Options/ADB settings. Re-run: bash scripts/stb.sh unlock --wait-only"
ok "Developer Options + ADB enabled and set to survive reboots"
clear_queued

echo
echo "Next:  bash scripts/stb.sh clean"
