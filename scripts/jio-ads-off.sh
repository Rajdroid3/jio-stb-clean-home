#!/usr/bin/env bash
# Disable Jio's ad, telemetry, promo and OTA services. Idempotent and reversible.
#
#   bash scripts/jio-ads-off.sh [ip:5555] [--strict]
#
# Default  : removes ads/telemetry/OTA only. Every app you can open still opens.
# --strict : also disables Jio Store and the Jio promo apps (games, news, cloud PC).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

STRICT=0
TARGET=""
for a in "$@"; do
  case "$a" in
    --strict) STRICT=1 ;;
    -h|--help) usage_block "$0"; exit 0 ;;
    *) TARGET="$a" ;;
  esac
done

if [ -z "$TARGET" ]; then
  TARGET="$(discover_adb_target)"
fi
TARGET="$(resolve_adb_target "$TARGET")"

info "Applying ad/telemetry/OTA lockdown on $TARGET"

# The package groups live in packages.txt, shared with the Windows port.
CORE="$(pkg_list core)"
STRICT_PKGS="$(pkg_list strict)"

PKGS="$CORE"
if [ "$STRICT" -eq 1 ]; then
  PKGS="$CORE $STRICT_PKGS"
fi

n=0
for p in $PKGS; do
  if box_shell "$TARGET" "pm disable-user --user 0 $p" >/dev/null 2>&1; then
    n=$((n + 1))
  fi
  box_shell "$TARGET" "am force-stop $p" >/dev/null 2>&1 || true
done
box_shell "$TARGET" 'settings put global ota_disable_automatic_update 1' >/dev/null 2>&1 || true
enable_persistent_adb "$TARGET" \
  || die "Could not store persistent Developer Options/ADB settings. Re-run: bash scripts/stb.sh clean $TARGET"
ok "Developer Options + ADB enabled and set to survive reboots"

ok "Disabled $n package(s); automatic OTA updates off"
if [ "$STRICT" -eq 1 ]; then
  ok "Strict mode: Jio Store and promo apps disabled"
fi
echo
echo "  Restore everything with:  bash scripts/jio-restore-home.sh $TARGET"
