#!/usr/bin/env bash
# Sets the Minisforum EC fan/thermal mode - the Linux equivalent of
# Minisforum Space's setThermalMode(). Works only with the minispace-fand
# service installed (fan/minispace-fan-setup.sh), which owns the EC and
# applies requests written to /run/minispace/fan_request.
#
#   1 = power saving (Quiet)   quietest curve
#   2 = balanced
#   3 = performance (Max)      most aggressive; ~6800 rpm measured at 90C
#
# The fan follows the selected mode's temperature curve; there is no
# fixed 100% duty command on this EC.
set -uo pipefail

REQUEST=/run/minispace/fan_request
MODE_FILE=/run/minispace/ec_mode

usage() { echo "usage: $0 get | set <1|2|3>" >&2; exit 1; }

case "${1:-}" in
  get)
    cat "$MODE_FILE" 2>/dev/null || true
    ;;
  set)
    want="${2:-}"
    [[ "$want" =~ ^[123]$ ]] || usage
    if [ ! -w "$REQUEST" ] || [ -L "$REQUEST" ]; then
      echo "error: fan control needs the minispace-fand service - see README (Fan)" >&2
      exit 1
    fi
    printf '%s\n' "$want" > "$REQUEST"
    # The daemon polls every second; wait briefly for it to apply.
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      [ "$(cat "$MODE_FILE" 2>/dev/null)" = "$want" ] && { echo "$want"; exit 0; }
      sleep 0.3
    done
    echo "error: fan mode did not change; check: journalctl -u minispace-fand" >&2
    exit 1
    ;;
  *) usage ;;
esac
