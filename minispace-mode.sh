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
  echo "       $0 set <profile-key> <tctlTemp> [applyRefresh:0|1]" >&2
  echo "         applyRefresh defaults to 1; pass 0 to leave the display" >&2
  echo "         refresh rate alone (TDP/EC fan mode still switch)" >&2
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
  # in profiles.json order, for the panel to render as buttons. A profile's
  # maxHz can be the sentinel "max" (resolve to this monitor's own highest
  # available rate, probed fresh) instead of a literal number - resolved
  # here, once, to an actual number before the panel ever sees it, since the
  # QML side does plain numeric comparisons (maxHz > 0) and has no notion of
  # the sentinel.
  list)
    require_jq
    pf="$(profiles_file)"
    resolved_max=0
    if jq -e '.[] | select(.maxHz == "max")' "$pf" >/dev/null 2>&1; then
      resolved_max=$("$SCRIPT_DIR/minispace-refresh.sh" list 2>/dev/null | tr ',' '\n' | sort -n | tail -1)
      [[ "$resolved_max" =~ ^[0-9]+$ ]] || resolved_max=0
    fi
    jq -r --arg resolvedMax "$resolved_max" '.[] | [
      .key,
      .label,
      (if .wattsSlow and .wattsFast and (.wattsSlow != .wattsFast)
        then "\(.wattsSlow)-\(.wattsFast)W"
        else "\((.wattsStapm // .watts))W"
        end),
      (if .maxHz == "max" then $resolvedMax else (.maxHz // 0 | tostring) end),
      ((.wattsStapm // .watts) | tostring),
      (.ecMode // 0 | tostring)
    ] | @tsv' "$pf"
    ;;

  set)
    require_jq
    key="${2:-}"
    tctl="${3:-95}"
    applyRefresh="${4:-1}"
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

    # One pkexec call for the TDP write, the EPP write, and a verification
    # read, so switching profiles prompts for authentication at most once
    # rather than per-file (or per-check). `rc` captures the TDP/EPP chain's
    # own exit status before the verification read runs, so a read-only
    # `ryzenadj -i` failure (e.g. ryzen_smu not loaded) never masks it as a
    # set failure, and never lets a successful verify mask a real one.
    priv_cmd="'$ryzenadj_bin' --stapm-limit=$stapm --fast-limit=$fast --slow-limit=$slow --tctl-temp=$tctl"
    priv_cmd="$priv_cmd && for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do echo $epp > \"\$f\" 2>/dev/null || true; done"
    priv_cmd="$priv_cmd; rc=\$?; '$ryzenadj_bin' -i; exit \$rc"

    if ! pkexec bash -c "$priv_cmd" >/tmp/minispace.out 2>/tmp/minispace.err; then
      echo "error: profile switch failed - see /tmp/minispace.err" >&2
      echo "  common causes: msr kernel module not loaded (modprobe msr)," >&2
      echo "  no polkit agent running, or ryzenadj unsupported on this chip." >&2
      exit 1
    fi

    # Verify the write actually landed, rather than trusting pkexec's exit
    # code alone. Only fast-limit/slow-limit/tctl-temp are checked: they're
    # static setpoints and should match what we asked for (within rounding).
    # stapm-limit is deliberately skipped - it's AMD's STAPM model, a live
    # register that drifts over time on its own even with nothing changed
    # (confirmed 2026-12-05: idle reads 2s apart varied 28-34W), so comparing
    # it to the requested value would flag constant false positives.
    get_limit() {  # get_limit <label-pattern>
      awk -F'|' -v pat="$1" '$2 ~ pat { v=$3; gsub(/^[ \t]+|[ \t]+$/, "", v); print v; exit }' /tmp/minispace.out
    }
    check_limit() {  # check_limit <label> <actual> <requested-watts> <tolerance-watts>
      local label="$1" actual="$2" requested="$3" tol="$4"
      if [ -z "$actual" ]; then
        echo "note: could not verify $label (no readback - is ryzen_smu loaded? see README)" >&2
        return
      fi
      awk -v a="$actual" -v r="$requested" -v t="$tol" -v l="$label" '
        BEGIN {
          diff = r - a; if (diff < 0) diff = -diff
          if (diff > t) {
            if (a < r) printf "note: %s requested %.1fW, platform applied %.1fW - likely a firmware/SMU ceiling below what was asked, not a failure (see README Benchmarks)\n", l, r, a
            else printf "note: %s requested %.1fW, platform reports %.1fW (higher than requested - unexpected)\n", l, r, a
          }
        }' >&2
    }
    check_limit "fast-limit" "$(get_limit "PPT LIMIT FAST")" "$(awk -v f="$fast" 'BEGIN { print f / 1000 }')" 0.5
    check_limit "slow-limit" "$(get_limit "PPT LIMIT SLOW")" "$(awk -v s="$slow" 'BEGIN { print s / 1000 }')" 0.5
    check_limit "tctl-temp"  "$(get_limit "THM LIMIT CORE")" "$tctl" 0.5

    echo "$key" > "$STATE_FILE"

    if [ "$applyRefresh" != "0" ] && [ -n "$maxHz" ] && [ "$maxHz" != "0" ] && [ "$maxHz" != "null" ]; then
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
