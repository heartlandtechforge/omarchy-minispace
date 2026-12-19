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

# AMD's SMU (ryzenadj) and Intel's RAPL (powercap sysfs) are both read here
# as "cpu_vendor", not "is this Minisforum" - the plugin itself has never
# been Minisforum-specific at the TDP layer, see README Portability.
cpu_vendor() {
  case "$(awk -F: '/^vendor_id/ { gsub(/^[ \t]+/, "", $2); print $2; exit }' /proc/cpuinfo 2>/dev/null)" in
    GenuineIntel) echo intel ;;
    AuthenticAMD) echo amd ;;
    *) echo unknown ;;
  esac
}

# Top-level package-domain RAPL zones (constraint_0 = PL1, constraint_1 =
# PL2). Deliberately skips core/uncore/dram sub-zones (intel-rapl:N:M) -
# the package-level budget is the actual analog to AMD's chip-wide STAPM.
intel_rapl_zones() {
  for z in /sys/class/powercap/intel-rapl/intel-rapl:*/; do
    [ -f "${z}name" ] || continue
    case "$(cat "${z}name" 2>/dev/null)" in
      package-*) echo "$z" ;;
    esac
  done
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

    # Everything below this point gets interpolated, unquoted, into a
    # string handed to `pkexec bash -c ...` - a root shell. stapm/slow/fast
    # come from jq arithmetic so they're already plain integers, but $epp
    # can come straight from a user-editable profiles.json (the ".epp"
    # override) and $tctl from this script's own CLI arg, so both are
    # validated here, at the privilege boundary, rather than trusted.
    # kernel's energy_performance_preference accepts exactly these strings.
    case "$epp" in
      default|performance|balance_performance|balance_power|power) ;;
      *)
        echo "error: profile '$key' has an invalid epp value '$epp' - must be one of default/performance/balance_performance/balance_power/power" >&2
        exit 1
        ;;
    esac
    for n in "$stapm" "$slow" "$fast" "$tctl"; do
      [[ "$n" =~ ^[0-9]+$ ]] || { echo "error: non-numeric value '$n' computed for profile '$key' - refusing to build a privileged command from it" >&2; exit 1; }
    done

    # Private, unpredictable temp files for this run only - a fixed path
    # like /tmp/minispace.out would let another local user pre-plant a
    # symlink there ahead of the privileged write. Cleaned up on exit
    # either way.
    out_file="$(mktemp)"
    err_file="$(mktemp)"
    trap 'rm -f "$out_file" "$err_file"' EXIT

    check_limit() {  # check_limit <label> <actual> <requested> <tolerance> [unit, default W]
      local label="$1" actual="$2" requested="$3" tol="$4" unit="${5:-W}"
      if [ -z "$actual" ]; then
        echo "note: could not verify $label (no readback)" >&2
        return
      fi
      awk -v a="$actual" -v r="$requested" -v t="$tol" -v l="$label" -v u="$unit" '
        BEGIN {
          diff = r - a; if (diff < 0) diff = -diff
          if (diff > t) {
            if (a < r) printf "note: %s requested %.1f%s, platform applied %.1f%s - likely a firmware/SMU ceiling below what was asked, not a failure (see README Benchmarks)\n", l, r, u, a, u
            else printf "note: %s requested %.1f%s, platform reports %.1f%s (higher than requested - unexpected)\n", l, r, u, a, u
          }
        }' >&2
    }

    vendor="$(cpu_vendor)"
    case "$vendor" in
      amd)
        ryzenadj_bin="$(command -v ryzenadj || true)"
        if [ -z "$ryzenadj_bin" ]; then
          echo "error: ryzenadj not found in PATH. Install it first (AUR: ryzenadj-git) - see README." >&2
          exit 1
        fi
        # Resolved via this (unprivileged) user's own PATH, which something
        # else running as that user could have poisoned earlier - don't
        # trust that resolution for a binary about to run as root. Require
        # it to actually be the one at the one real, fixed install location
        # ryzenadj-git uses, not wherever PATH happened to point.
        if [ "$ryzenadj_bin" != "/usr/bin/ryzenadj" ] || [ ! -x /usr/bin/ryzenadj ]; then
          echo "error: ryzenadj resolved to '$ryzenadj_bin', not the expected /usr/bin/ryzenadj - refusing to run it as root. Reinstall via the AUR package (ryzenadj-git) rather than a manual build elsewhere." >&2
          exit 1
        fi
        ryzenadj_bin="/usr/bin/ryzenadj"

        # One pkexec call for the TDP write, the EPP write, and a
        # verification read, so switching profiles prompts for
        # authentication at most once rather than per-file (or per-check).
        # `rc` captures the TDP/EPP chain's own exit status before the
        # verification read runs, so a read-only `ryzenadj -i` failure
        # (e.g. ryzen_smu not loaded) never masks it as a set failure, and
        # never lets a successful verify mask a real one.
        priv_cmd="'$ryzenadj_bin' --stapm-limit=$stapm --fast-limit=$fast --slow-limit=$slow --tctl-temp=$tctl"
        priv_cmd="$priv_cmd && for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do echo $epp > \"\$f\" 2>/dev/null || true; done"
        priv_cmd="$priv_cmd; rc=\$?; '$ryzenadj_bin' -i; exit \$rc"

        if ! pkexec bash -c "$priv_cmd" >"$out_file" 2>"$err_file"; then
          echo "error: profile switch failed:" >&2
          cat "$err_file" >&2
          echo "  common causes: msr kernel module not loaded (modprobe msr)," >&2
          echo "  no polkit agent running, or ryzenadj unsupported on this chip." >&2
          exit 1
        fi

        # Only fast-limit/slow-limit/tctl-temp are checked: they're static
        # setpoints and should match what was asked for (within rounding).
        # stapm-limit is deliberately skipped - it's AMD's STAPM model, a
        # live register that drifts on its own even with nothing changed
        # (confirmed 2026-12-05: idle reads 2s apart varied 28-34W), so
        # comparing it to the requested value would be a constant false
        # positive.
        get_limit() {  # get_limit <label-pattern>
          awk -F'|' -v pat="$1" '$2 ~ pat { v=$3; gsub(/^[ \t]+|[ \t]+$/, "", v); print v; exit }' "$out_file"
        }
        check_limit "fast-limit" "$(get_limit "PPT LIMIT FAST")" "$(awk -v f="$fast" 'BEGIN { print f / 1000 }')" 0.5
        check_limit "slow-limit" "$(get_limit "PPT LIMIT SLOW")" "$(awk -v s="$slow" 'BEGIN { print s / 1000 }')" 0.5
        check_limit "tctl-temp"  "$(get_limit "THM LIMIT CORE")" "$tctl" 0.5 "°C"
        ;;

      intel)
        # RAPL via the standard powercap sysfs interface - Intel's analog
        # to AMD's STAPM/PPT, and mainlined (no out-of-tree driver, unlike
        # ryzen_smu). PL1 (constraint_0, sustained) <- stapm, PL2
        # (constraint_1, short-term boost) <- fast. Intel's 2-tier model
        # has no analog to AMD's third "slow" tier, so that value and
        # tctl-temp (no generic writable thermal-floor equivalent found)
        # are unused here - see README Portability.
        #
        # UNVERIFIED: written and reasoned from the standard kernel
        # interface, never run on real Intel hardware. If you're reading
        # this because it just ran on yours, please open an issue with
        # whether it actually worked - see README Known gaps.
        echo "note: Intel RAPL power-limit path is unverified on real hardware - please report results, see README" >&2

        mapfile -t zones < <(intel_rapl_zones)
        if [ "${#zones[@]}" -eq 0 ]; then
          echo "error: no RAPL package zone found under /sys/class/powercap/intel-rapl - this platform may not expose it, or the intel_rapl_common module isn't loaded (modprobe intel_rapl_common)" >&2
          exit 1
        fi

        pl1_uw=$((stapm * 1000))
        pl2_uw=$((fast * 1000))
        priv_cmd=""
        for z in "${zones[@]}"; do
          priv_cmd="$priv_cmd echo $pl1_uw > '${z}constraint_0_power_limit_uw' 2>/dev/null || true;"
          priv_cmd="$priv_cmd echo $pl2_uw > '${z}constraint_1_power_limit_uw' 2>/dev/null || true;"
        done
        priv_cmd="$priv_cmd for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do echo $epp > \"\$f\" 2>/dev/null || true; done"

        if ! pkexec bash -c "$priv_cmd" >"$out_file" 2>"$err_file"; then
          echo "error: profile switch failed:" >&2
          cat "$err_file" >&2
          echo "  common causes: no polkit agent running, RAPL limits locked by firmware," >&2
          echo "  or this platform doesn't expose /sys/class/powercap/intel-rapl." >&2
          exit 1
        fi

        # The constraint_*_power_limit_uw files are world-readable (only
        # the write needs root), so this reads them back as the normal
        # user - no second privileged call needed.
        for z in "${zones[@]}"; do
          got_pl1_uw=$(cat "${z}constraint_0_power_limit_uw" 2>/dev/null || echo "")
          got_pl2_uw=$(cat "${z}constraint_1_power_limit_uw" 2>/dev/null || echo "")
          zname=$(cat "${z}name" 2>/dev/null || echo "$z")
          check_limit "$zname PL1" "$(awk -v v="$got_pl1_uw" 'BEGIN{ if (v!="") print v/1e6 }')" "$(awk -v p="$pl1_uw" 'BEGIN{print p/1e6}')" 0.5
          check_limit "$zname PL2" "$(awk -v v="$got_pl2_uw" 'BEGIN{ if (v!="") print v/1e6 }')" "$(awk -v p="$pl2_uw" 'BEGIN{print p/1e6}')" 0.5
        done
        ;;

      *)
        echo "error: unrecognized CPU vendor in /proc/cpuinfo (neither GenuineIntel nor AuthenticAMD) - profile switching isn't implemented for this hardware." >&2
        exit 1
        ;;
    esac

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
