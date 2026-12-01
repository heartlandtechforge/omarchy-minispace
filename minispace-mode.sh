#!/usr/bin/env bash
# Power-mode switcher. This is the Linux equivalent of Minisforum Space's
# setThermalMode()/getThermalMode(): quiet/balanced/performance presets.
#
# Minisforum Space does this on Windows by loading minisforum.dll (backed by
# the WinRing0 kernel driver) and writing an EC-level thermal-mode byte.
# That exact EC register/value pair is not reverse-engineered here, so this
# script reaches the same goal a different way that's well-supported on
# Linux APUs: ryzenadj sets the SMU power limits (STAPM/fast/slow + Tctl)
# directly, and amd-pstate's energy_performance_preference biases the
# scheduler the same direction. Tune the wattage per mode in the plugin
# settings if these defaults run hot/cold for your unit.
set -uo pipefail

STATE_DIR="$HOME/.local/state/minispace"
STATE_FILE="$STATE_DIR/mode"
mkdir -p "$STATE_DIR"

usage() {
  echo "usage: $0 get" >&2
  echo "       $0 set <quiet|balanced|performance> <quietWatts> <balancedWatts> <performanceWatts> <tctlTemp>" >&2
  exit 1
}

cmd="${1:-}"
case "$cmd" in
  get)
    if [ -f "$STATE_FILE" ]; then cat "$STATE_FILE"; else echo "balanced"; fi
    ;;

  set)
    mode="${2:-}"
    quiet_w="${3:-15}"
    bal_w="${4:-28}"
    perf_w="${5:-45}"
    tctl="${6:-95}"

    case "$mode" in
      quiet)       watts="$quiet_w"; epp="power" ;;
      balanced)    watts="$bal_w";   epp="balance_power" ;;
      performance) watts="$perf_w";  epp="performance" ;;
      *) usage ;;
    esac

    ryzenadj_bin="$(command -v ryzenadj || true)"
    if [ -z "$ryzenadj_bin" ]; then
      echo "error: ryzenadj not found in PATH. Install it first (AUR: ryzenadj-git) - see README." >&2
      exit 1
    fi

    stapm=$(( watts * 1000 ))
    slow=$(( stapm ))
    fast=$(( stapm * 12 / 10 ))

    # One pkexec call for both the TDP write and the EPP write, so switching
    # modes prompts for authentication at most once rather than per-file.
    priv_cmd="'$ryzenadj_bin' --stapm-limit=$stapm --fast-limit=$fast --slow-limit=$slow --tctl-temp=$tctl"
    priv_cmd="$priv_cmd && for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do echo $epp > \"\$f\" 2>/dev/null || true; done"

    if ! pkexec bash -c "$priv_cmd" >/tmp/minispace.out 2>/tmp/minispace.err; then
      echo "error: mode switch failed - see /tmp/minispace.err" >&2
      echo "  common causes: msr kernel module not loaded (modprobe msr)," >&2
      echo "  no polkit agent running, or ryzenadj unsupported on this chip." >&2
      exit 1
    fi

    echo "$mode" > "$STATE_FILE"
    echo "$mode"
    ;;

  *) usage ;;
esac
