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
      brightnessctl -m 2>/dev/null | awk -F, '{gsub("%","",$4); print $4}'
    else
      echo "error: brightnessctl not installed" >&2
      exit 1
    fi
    ;;
  set)
    pct="${2:-}"
    [ -n "$pct" ] || usage
    if ! command -v brightnessctl >/dev/null 2>&1; then
      echo "error: brightnessctl not installed" >&2
      exit 1
    fi
    brightnessctl set "${pct}%" >/dev/null
    brightnessctl -m 2>/dev/null | awk -F, '{gsub("%","",$4); print $4}'
    ;;
  *) usage ;;
esac
