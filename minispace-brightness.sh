#!/usr/bin/env bash
# Screen brightness control - equivalent of Minisforum Space's
# getScreenBrightness()/setScreenBrightness(). Uses brightnessctl, which
# ships udev rules on most distros so no root is needed for normal users
# in the `video` group.
set -uo pipefail

usage() { echo "usage: $0 get|set <percent>" >&2; exit 1; }

cmd="${1:-}"
case "$cmd" in
  get)
    if command -v brightnessctl >/dev/null 2>&1; then
      brightnessctl -c backlight -m 2>/dev/null | head -n1 | awk -F, '{gsub("%","",$4); print $4}'
    else
      echo "error: brightnessctl not installed" >&2
      exit 1
    fi
    ;;
  set)
    pct="${2:-}"
    # The caller (Panel.qml) always clamps to a plain 1-100 integer before
    # calling, but this script is also directly callable - validate rather
    # than trust, so an unexpected value here is caught and reported
    # instead of handed straight to brightnessctl.
    [[ "$pct" =~ ^[0-9]+$ ]] && [ "$pct" -ge 0 ] && [ "$pct" -le 100 ] || usage
    if ! command -v brightnessctl >/dev/null 2>&1; then
      echo "error: brightnessctl not installed" >&2
      exit 1
    fi
    brightnessctl -c backlight set "${pct}%" >/dev/null
    brightnessctl -c backlight -m 2>/dev/null | head -n1 | awk -F, '{gsub("%","",$4); print $4}'
    ;;
  *) usage ;;
esac
