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

INTEL_PROFILES="$SCRIPT_DIR/profiles-intel.json"
BASELINE_FILE="$STATE_DIR/intel-baseline"
MODE_BOOT_FILE="$STATE_DIR/mode-boot"

profiles_file() {
  if [ -f "$USER_PROFILES" ]; then echo "$USER_PROFILES"
  elif [ "$(cpu_vendor)" = "intel" ]; then echo "$INTEL_PROFILES"
  else echo "$DEFAULT_PROFILES"
  fi
}

boot_id() { cat /proc/sys/kernel/random/boot_id; }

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

# The firmware's own limits, saved before this script's first write of each
# boot (a reboot restores them). They are the ceiling for every profile and
# what a "firmware" profile puts back.
baseline_is_current() {
  [ -f "$BASELINE_FILE" ] && [ "$(head -n1 "$BASELINE_FILE")" = "$(boot_id)" ]
}

save_baseline() {  # save_baseline <zone>...
  baseline_is_current && return 0
  {
    boot_id
    for z in "$@"; do
      echo "$z $(cat "${z}constraint_0_power_limit_uw") $(cat "${z}constraint_1_power_limit_uw")"
    done
    echo "epp $(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null)"
  } > "$BASELINE_FILE"
}

baseline_limits() {  # baseline_limits <zone> -> "pl1_uw pl2_uw"
  if baseline_is_current; then
    awk -v z="$1" '$1 == z { print $2, $3; exit }' "$BASELINE_FILE"
  else
    echo "$(cat "$1constraint_0_power_limit_uw") $(cat "$1constraint_1_power_limit_uw")"
  fi
}

# What a profile means on one RAPL zone. "percent" is of the CPU's rated
# power; "stock" holds the rated power with the firmware's burst limit;
# "firmware" is exactly what the motherboard set; and plain watt profiles (a
# user's own profiles.json) still work. None can exceed the firmware's values.
intel_limits() {  # intel_limits <zone> <profile-json> -> "pl1_uw pl2_uw"
  local base1 base2 rated
  read -r base1 base2 <<< "$(baseline_limits "$1")"
  [[ "$base1" =~ ^[0-9]+$ && "$base2" =~ ^[0-9]+$ ]] || return 1
  rated=$(cat "$1constraint_0_max_power_uw" 2>/dev/null)
  [[ "$rated" =~ ^[1-9][0-9]*$ ]] || rated=$base1
  jq -r --argjson b1 "$base1" --argjson b2 "$base2" --argjson rated "$rated" '
    (if .firmware == true then [$b1, $b2]
     elif .stock == true then [$rated, $b2]
     elif .percent then ($rated * ([.percent, 100] | min) / 100) as $t | [$t, $t]
     else ((.wattsStapm // .watts) * 1000000) as $w
       | [$w, (if .wattsFast then .wattsFast * 1000000 else $w * 1.2 end)]
     end)
    | "\([.[0], $b1] | min | floor) \([.[1], $b2] | min | floor)"
  ' <<< "$2"
}

cmd="${1:-}"
case "$cmd" in
  get)
    # On Intel a reboot puts the firmware limits back, so a mode saved in an
    # earlier boot is no longer in effect.
    if [ "$(cpu_vendor)" = "intel" ] \
        && [ "$(cat "$MODE_BOOT_FILE" 2>/dev/null)" != "$(boot_id)" ] \
        && fw_key="$(jq -er 'first(.[] | select(.firmware == true) | .key)' "$(profiles_file)" 2>/dev/null)"; then
      echo "$fw_key"
    elif [ -f "$STATE_FILE" ]; then cat "$STATE_FILE"; else echo "balanced"; fi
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
    source_json="$(cat "$pf")"
    if [ "$(cpu_vendor)" = "intel" ]; then
      zone="$(intel_rapl_zones | head -n1)"
      if [ -n "$zone" ]; then
        source_json="$(jq -c '.[]' "$pf" | while IFS= read -r p; do
          if jq -e '.percent or .stock == true or .firmware == true' <<< "$p" >/dev/null; then
            read -r pl1 pl2 <<< "$(intel_limits "$zone" "$p")"
            jq -c --argjson a "${pl1:-0}" --argjson b "${pl2:-0}" '
              (.watts = ($a / 1000000 | round))
              | .wattsSlow = .watts | .wattsFast = ($b / 1000000 | round)' <<< "$p"
          else
            printf '%s\n' "$p"
          fi
        done | jq -s '.')"
      fi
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
    ] | @tsv' <<< "$source_json"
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

    vendor="$(cpu_vendor)"
    relative=0
    if jq -e '.percent or .stock == true or .firmware == true' <<< "$profile" >/dev/null; then
      if [ "$vendor" != "intel" ]; then
        echo "error: profile '$key' uses percent/stock/firmware, which is Intel-only" >&2
        exit 1
      fi
      relative=1
      stapm=0 slow=0 fast=0 watts_for_epp=0
    else
      stapm=$(echo "$profile" | jq -r '((.wattsStapm // .watts) * 1000) | floor')
      slow=$(echo "$profile" | jq -r 'if .wattsSlow then ((.wattsSlow * 1000) | floor) else ((((.wattsStapm // .watts)) * 1000) | floor) end')
      fast=$(echo "$profile" | jq -r 'if .wattsFast then ((.wattsFast * 1000) | floor) else ((((.wattsStapm // .watts)) * 1000 * 1.2) | floor) end')
      watts_for_epp=$(echo "$profile" | jq -r '(.wattsStapm // .watts) | floor')
    fi
    maxHz=$(echo "$profile" | jq -r '.maxHz // 0')
    epp=$(echo "$profile" | jq -r '.epp // empty')

    if [ -z "$epp" ] && [ "$relative" = "1" ]; then
      if jq -e '.firmware == true' <<< "$profile" >/dev/null; then
        baseline_is_current && epp="$(awk '$1 == "epp" { print $2 }' "$BASELINE_FILE")"
        [ -n "$epp" ] || epp="$(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null)"
        [ -n "$epp" ] || epp="default"
      else
        epp="$(jq -r 'if .stock == true then "balance_performance" elif .percent <= 50 then "balance_power" elif .percent < 100 then "balance_performance" else "performance" end' <<< "$profile")"
      fi
    elif [ -z "$epp" ]; then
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

    check_limit() {  # check_limit <label> <actual> <requested-watts> <tolerance-watts>
      local label="$1" actual="$2" requested="$3" tol="$4"
      if [ -z "$actual" ]; then
        echo "note: could not verify $label (no readback)" >&2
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
        check_limit "tctl-temp"  "$(get_limit "THM LIMIT CORE")" "$tctl" 0.5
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
        mapfile -t zones < <(intel_rapl_zones)
        if [ "${#zones[@]}" -eq 0 ]; then
          echo "error: no RAPL package zone found under /sys/class/powercap/intel-rapl - this platform may not expose it, or the intel_rapl_common module isn't loaded (modprobe intel_rapl_common)" >&2
          exit 1
        fi

        save_baseline "${zones[@]}"

        priv_cmd=""
        wanted=()
        for z in "${zones[@]}"; do
          read -r pl1_uw pl2_uw <<< "$(intel_limits "$z" "$profile")"
          [[ "$pl1_uw" =~ ^[1-9][0-9]*$ && "$pl2_uw" =~ ^[1-9][0-9]*$ ]] \
            || { echo "error: could not work out power limits for profile '$key'" >&2; exit 1; }
          wanted+=("$pl1_uw $pl2_uw")
          priv_cmd="$priv_cmd echo $pl1_uw > '${z}constraint_0_power_limit_uw';"
          priv_cmd="$priv_cmd echo $pl2_uw > '${z}constraint_1_power_limit_uw';"
        done
        priv_cmd="$priv_cmd for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do echo $epp > \"\$f\" 2>/dev/null || true; done"

        if ! pkexec bash -c "$priv_cmd" >"$out_file" 2>"$err_file"; then
          echo "error: profile switch failed:" >&2
          cat "$err_file" >&2
          echo "  common causes: password prompt cancelled, no polkit agent running," >&2
          echo "  or RAPL limits locked by firmware." >&2
          exit 1
        fi

        # Read back: a locked or clamped limit must not report success. The
        # files are world-readable, so this needs no second privileged call.
        failed=0
        for i in "${!zones[@]}"; do
          z="${zones[$i]}"
          read -r pl1_uw pl2_uw <<< "${wanted[$i]}"
          for pair in "0 $pl1_uw" "1 $pl2_uw"; do
            read -r c want <<< "$pair"
            got=$(cat "${z}constraint_${c}_power_limit_uw" 2>/dev/null || echo 0)
            diff=$((want - got))
            if [ "${diff#-}" -gt 500000 ]; then
              echo "error: PL$((c + 1)) did not apply: asked for $((want / 1000000))W, firmware kept $((got / 1000000))W" >&2
              failed=1
            fi
          done
        done
        [ "$failed" = "0" ] || exit 1
        ;;

      *)
        echo "error: unrecognized CPU vendor in /proc/cpuinfo (neither GenuineIntel nor AuthenticAMD) - profile switching isn't implemented for this hardware." >&2
        exit 1
        ;;
    esac

    echo "$key" > "$STATE_FILE"
    boot_id > "$MODE_BOOT_FILE"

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
