#!/usr/bin/env bash
# Power/refresh-rate profile switcher - the Linux equivalent of Minisforum
# Space's setThermalMode(), extended from 3 fixed presets to any number of
# user-defined profiles. Each profile also carries a target display refresh
# rate, mirroring stock Minisforum Space itself: it bumps the V3's screen to
# 165Hz in Performance mode and drops it to 60Hz in lower modes.
#
# Profiles live in profiles.json, shipped with the plugin. Drop an override
# at ~/.config/minispace/profiles.json to customize without losing your
# edits on `omarchy plugin update` (which pulls a fresh copy of the plugin's
# own files).
set -uo pipefail

STATE_DIR="$HOME/.local/state/minispace"
STATE_FILE="$STATE_DIR/mode"
mkdir -p "$STATE_DIR"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_PROFILES="$HOME/.config/minispace/profiles.json"
DEFAULT_PROFILES="$SCRIPT_DIR/profiles.json"

profiles_file() {
  if [ -f "$USER_PROFILES" ]; then echo "$USER_PROFILES"; else echo "$DEFAULT_PROFILES"; fi
}

usage() {
  echo "usage: $0 get" >&2
  echo "       $0 list" >&2
  echo "       $0 set <profile-key> <tctlTemp>" >&2
  exit 1
}

require_jq() {
  command -v jq >/dev/null 2>&1 || { echo "error: jq not found (pacman -S jq)" >&2; exit 1; }
}

cmd="${1:-}"
case "$cmd" in
  get)
    if [ -f "$STATE_FILE" ]; then cat "$STATE_FILE"; else echo "balanced"; fi
    ;;

  # Emits "key<TAB>label<TAB>wattsLabel<TAB>maxHz<TAB>wattsNum<TAB>ecMode" per profile,
  # in profiles.json order, for the panel to render as buttons.
  list)
    require_jq
    pf="$(profiles_file)"
    jq -r '.[] | [
      .key,
      .label,
      (if .wattsSlow and .wattsFast and (.wattsSlow != .wattsFast)
        then "\(.wattsSlow)-\(.wattsFast)W"
        else "\((.wattsStapm // .watts))W"
        end),
      (.maxHz // 0 | tostring),
      ((.wattsStapm // .watts) | tostring),
      (.ecMode // 0 | tostring)
    ] | @tsv' "$pf"
    ;;

  set)
    require_jq
    key="${2:-}"
    tctl="${3:-95}"
    [ -n "$key" ] || usage

    pf="$(profiles_file)"
    profile="$(jq -c --arg k "$key" '.[] | select(.key == $k)' "$pf")"
    if [ -z "$profile" ]; then
      echo "error: no profile '$key' in $pf" >&2
      exit 1
    fi

    stapm=$(echo "$profile" | jq -r '((.wattsStapm // .watts) * 1000) | floor')
    slow=$(echo "$profile" | jq -r 'if .wattsSlow then ((.wattsSlow * 1000) | floor) else ((((.wattsStapm // .watts)) * 1000) | floor) end')
    fast=$(echo "$profile" | jq -r 'if .wattsFast then ((.wattsFast * 1000) | floor) else ((((.wattsStapm // .watts)) * 1000 * 1.2) | floor) end')
    watts_for_epp=$(echo "$profile" | jq -r '(.wattsStapm // .watts) | floor')
    maxHz=$(echo "$profile" | jq -r '.maxHz // 0')
    epp=$(echo "$profile" | jq -r '.epp // empty')

    if [ -z "$epp" ]; then
      if   [ "$watts_for_epp" -le 15 ]; then epp="power"
      elif [ "$watts_for_epp" -le 28 ]; then epp="balance_power"
      else epp="performance"
      fi
    fi

    ryzenadj_bin="$(command -v ryzenadj || true)"
    if [ -z "$ryzenadj_bin" ]; then
      echo "error: ryzenadj not found in PATH. Install it first (AUR: ryzenadj-git) - see README." >&2
      exit 1
    fi

    # One pkexec call for both the TDP write and the EPP write, so switching
    # profiles prompts for authentication at most once rather than per-file.
    priv_cmd="'$ryzenadj_bin' --stapm-limit=$stapm --fast-limit=$fast --slow-limit=$slow --tctl-temp=$tctl"
    priv_cmd="$priv_cmd && for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do echo $epp > \"\$f\" 2>/dev/null || true; done"

    if ! pkexec bash -c "$priv_cmd" >/tmp/minispace.out 2>/tmp/minispace.err; then
      echo "error: profile switch failed - see /tmp/minispace.err" >&2
      echo "  common causes: msr kernel module not loaded (modprobe msr)," >&2
      echo "  no polkit agent running, or ryzenadj unsupported on this chip." >&2
      exit 1
    fi

    echo "$key" > "$STATE_FILE"

    if [ -n "$maxHz" ] && [ "$maxHz" != "0" ] && [ "$maxHz" != "null" ]; then
      "$SCRIPT_DIR/minispace-refresh.sh" set "$maxHz" >/dev/null 2>&1 || true
    fi

    # EC fan/thermal mode, the part of Minisforum Space's setThermalMode()
    # that ryzenadj can't reach. Needs the optional minispace-fand service;
    # skipped silently without it.
    ecMode=$(echo "$profile" | jq -r '.ecMode // empty')
    if [[ "$ecMode" =~ ^[123]$ ]] && [ -w /run/minispace/fan_request ]; then
      "$SCRIPT_DIR/minispace-fan.sh" set "$ecMode" >/dev/null 2>&1 || true
    fi

    echo "$key"
    ;;

  *) usage ;;
esac
