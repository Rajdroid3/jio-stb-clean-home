#!/usr/bin/env bash
# One entry point for every Linux and macOS step. Mirrors windows/stb.ps1 so an
# agent only has to learn one vocabulary:
#
#   doctor  start  stop  unlock  clean  verify  restore  connect  cleanup  next  help
#
#   bash scripts/stb.sh doctor           human-readable health check
#   bash scripts/stb.sh next             machine-readable state + next action
#   sudo bash scripts/stb.sh setup       prepare the laptop (root)
#   sudo bash scripts/stb.sh start       start the local ACS (root)
#   sudo bash scripts/stb.sh start --jhs start with the forged JHS TLS chain
#   bash scripts/stb.sh unlock           queue ADB + wait for the box
#   bash scripts/stb.sh unlock --queue   queue only (then the agent can prompt)
#   bash scripts/stb.sh unlock --wait-only  wait for ADB after the cold boot
#   bash scripts/stb.sh clean            back up, clean home, DNS/sleep, apps, reboot, verify
#   bash scripts/stb.sh verify           re-check after reboot and save screenshots
#   bash scripts/stb.sh restore          run the per-unit rollback
#   bash scripts/stb.sh connect          connect ADB over the LAN
#   sudo bash scripts/stb.sh stop        stop the stack, keep the network
#   sudo bash scripts/stb.sh cleanup     restore the laptop's networking
#
# clean, verify and restore default to 192.168.10.2:5555; pass another address to override.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"

usage() {
  awk 'NR==1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
}

# True when at least one argument is not a flag (i.e. a box address).
has_target() {
  local a
  for a in "$@"; do
    case "$a" in -*) ;; *) return 0 ;; esac
  done
  return 1
}

ACTION="${1:-help}"
[ $# -gt 0 ] && shift

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    # Build an absolute path: the agent may have been started from another
    # directory and cannot rely on a relative "scripts/stb.sh" working.
    local cmd a
    cmd="sudo bash $(printf '%q' "$HERE/stb.sh") $(printf '%q' "$ACTION")"
    for a in "$@"; do
      cmd="$cmd $(printf '%q' "$a")"
    done
    printf 'NEED_SUDO=1\n'
    printf 'NEXT_COMMAND=%s\n' "$cmd"
    printf 'NEXT_INSTRUCTION=This step needs root. Run the NEXT_COMMAND line in your terminal.\n'
    exit 3
  fi
}

case "$ACTION" in
  help|-h|--help) usage; exit 0 ;;
  next)   exec bash "$HERE/doctor.sh" --brief ;;
  doctor) exec bash "$HERE/doctor.sh" "$@" ;;
  setup)  need_root "$@"; exec bash "$HERE/setup-laptop.sh" "$@" ;;
  start)  need_root "$@"; exec bash "$HERE/start-acs.sh" "$@" ;;
  stop)   need_root "$@"; exec bash "$HERE/stop-acs.sh" "$@" ;;
  cleanup) need_root "$@"; exec bash "$HERE/cleanup.sh" "$@" ;;
  unlock) exec bash "$HERE/unlock-adb.sh" "$@" ;;
  clean)
    has_target "$@" || set -- "$@" "192.168.10.2:5555"
    exec bash "$HERE/jio-clean-home.sh" "$@"
    ;;
  verify)
    has_target "$@" || set -- "$@" "192.168.10.2:5555"
    exec bash "$HERE/verify-stb.sh" "$@"
    ;;
  restore)
    has_target "$@" || set -- "$@" "192.168.10.2:5555"
    exec bash "$HERE/jio-restore-home.sh" "$@"
    ;;
  connect) exec bash "$HERE/connect-stb.sh" "$@" ;;
  *)
    printf 'Unknown action: %s\n\n' "$ACTION" >&2
    usage >&2
    exit 2
    ;;
esac
