#!/usr/bin/env bash
# Sets the focused monitor's refresh rate - equivalent of Minisforum Space's
# changeDisplayFrequency(). Called by minispace-mode.sh whenever a profile
# defines a maxHz, by the panel's DISPLAY buttons, and callable directly.
#
#   minispace-refresh.sh list        rates available on the focused monitor
#   minispace-refresh.sh set <hz>    switch to one of them
#   minispace-refresh.sh set max     switch to the focused monitor's own
#                                     highest available rate - probed fresh
#                                     each call via `list`, not hardcoded, so
#                                     a profile using this adapts to whatever
#                                     panel is actually connected (the V3's
#                                     165Hz, or a different machine's 60/120/
#                                     240Hz/whatever its own EDID reports)
#
# Panels listed in displays.json (or ~/.config/minispace/displays.json) get
# custom modelines generated from their base timing, which unlocks rates the
# panel supports but doesn't advertise as presets (90/120Hz on the V3). Every
# listed rate, including the native ones, goes through a modeline: Hyprland
# won't leave a custom mode for a preset one via hl.monitor(), but switches
# between custom modes fine. Other monitors use Hyprland's preset modes.
#
# Only the refresh rate changes: position, scale and rotation are read back
# from hyprctl and passed through unchanged.
#
# Hyprland with a Lua config (current Omarchy) rejects `hyprctl keyword`
# while still exiting 0, so this uses `hyprctl eval` with hl.monitor() and
# falls back to `keyword` only for legacy hyprlang configs.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_DISPLAYS="$HOME/.config/minispace/displays.json"
DEFAULT_DISPLAYS="$SCRIPT_DIR/displays.json"

usage() { echo "usage: $0 list | set <hz>" >&2; exit 1; }

command -v hyprctl >/dev/null 2>&1 || { echo "error: hyprctl not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "error: jq not found (pacman -S jq)" >&2; exit 1; }

displays_file() {
  if [ -f "$USER_DISPLAYS" ]; then echo "$USER_DISPLAYS"; else echo "$DEFAULT_DISPLAYS"; fi
}

mon_json=$(hyprctl monitors -j 2>/dev/null) || { echo "error: hyprctl monitors failed" >&2; exit 1; }
# Prefer the focused monitor; fall back to the first one.
mon=$(echo "$mon_json" | jq -c '(map(select(.focused == true)) + .)[0] // empty')
[ -n "$mon" ] || { echo "error: no monitors reported by hyprctl" >&2; exit 1; }

name=$(echo "$mon" | jq -r '.name // ""')
desc=$(echo "$mon" | jq -r '.description // ""')
width=$(echo "$mon" | jq -r '.width // 0')
height=$(echo "$mon" | jq -r '.height // 0')
x=$(echo "$mon" | jq -r '.x // 0')
y=$(echo "$mon" | jq -r '.y // 0')
scale=$(echo "$mon" | jq -r '.scale // 1')
transform=$(echo "$mon" | jq -r '.transform // 0')

if [[ ! "$name" =~ ^[A-Za-z0-9_.-]+$ ]] || [ "$width" = "0" ]; then
  echo "error: could not read monitor geometry from hyprctl" >&2
  exit 1
fi

# Matching displays.json entry for this panel at its current resolution.
panel=""
df="$(displays_file)"
if [ -f "$df" ]; then
  panel=$(jq -c --arg d "$desc" --argjson w "$width" --argjson h "$height" '
    [ .[] | . as $p
      | select(($p.match // "") != "" and ($d | contains($p.match))
               and $p.hTimings[0] == $w and $p.vActive == $h) ][0] // empty' "$df" 2>/dev/null)
fi

list_rates() {
  if [ -n "$panel" ]; then
    echo "$panel" | jq -r '.rates | map(tostring) | join(",")'
  else
    echo "$mon" | jq -r --argjson w "$width" --argjson h "$height" '
      [ (.availableModes // [])[]
        | capture("^(?<w>[0-9]+)x(?<h>[0-9]+)@(?<r>[0-9.]+)Hz$")
        | select((.w | tonumber) == $w and (.h | tonumber) == $h)
        | (.r | tonumber | round) ] | unique | map(tostring) | join(",")'
  fi
}

case "${1:-}" in
  list)
    list_rates
    exit 0
    ;;
  set) ;;
  *) usage ;;
esac

target="${2:-}"
if [ "$target" = "max" ]; then
  target=$(list_rates | tr ',' '\n' | sort -n | tail -1)
  [ -n "$target" ] || { echo "error: could not determine a max refresh rate for ${name}" >&2; exit 1; }
fi
[[ "$target" =~ ^[0-9]+$ ]] || usage

if ! list_rates | tr ',' '\n' | grep -qx "$target"; then
  echo "error: ${name} has no ${target}Hz mode (available: $(list_rates))" >&2
  exit 1
fi

if [ -n "$panel" ]; then
  # Same pixel clock and horizontal timing; vertical total sized so that
  # pclk / (htotal * vtotal) = target, with the extra lines in the front porch.
  mode=$(echo "$panel" | jq -r --argjson hz "$target" '
    (.hTimings[3]) as $ht
    | ((.pixelClockMHz * 1000000 / $ht / $hz) | round) as $vt
    | ($vt - .vBack) as $vse
    | ($vse - .vSync) as $vss
    | if $vss <= .vActive then error("rate too high for this timing") else
        "modeline \(.pixelClockMHz) \(.hTimings | map(tostring) | join(" ")) \(.vActive) \($vss) \($vse) \($vt) \(.syncFlags // "")"
      end') || { echo "error: cannot build a ${target}Hz mode from $(displays_file)" >&2; exit 1; }
  mode="${mode% }"
else
  mode="${width}x${height}@${target}"
fi

# The mode string only ever contains digits, dots, spaces, x, @, letters of
# "modeline" and sync flags; refuse anything else before it reaches Lua.
[[ "$mode" =~ ^[A-Za-z0-9.@\ +-]+$ ]] || { echo "error: refusing unexpected mode string" >&2; exit 1; }

lua="hl.monitor({ output = \"${name}\", mode = \"${mode}\", position = \"${x}x${y}\", scale = ${scale}, transform = ${transform} })"
out=$(hyprctl eval "$lua" 2>&1)

if [ "$out" != "ok" ]; then
  # Legacy hyprlang config: eval is unavailable, keyword still works.
  spec="${name},${mode},${x}x${y},${scale},transform,${transform}"
  out=$(hyprctl keyword monitor "$spec" 2>&1)
  if [ "$out" != "ok" ]; then
    echo "error: hyprctl refused the monitor change: $out" >&2
    exit 1
  fi
fi

echo "$target"
