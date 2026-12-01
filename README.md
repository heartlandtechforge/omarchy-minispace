# MiniSpace

An Omarchy bar-widget plugin: a Minisforum Space-style power-mode switcher
and hardware dashboard, built for Minisforum mini PCs on Linux instead of
Windows. Built against this machine's hardware (Minisforum V3, AMD Ryzen 7
8840U "Hawk Point").

**This has not been run on an actual Omarchy/Hyprland/Quickshell box** - it
was written on a Windows machine by reverse-reading the installed
`Minisforum Space.exe` (an Electron app) and matching the real file/manifest
layout of two shipped Omarchy plugins (`joamag.sysmon`, `aarushdalal/omarchy-cloud-sync`).
Treat it as a strong first draft: install it, watch what breaks, fix it there.

## What Minisforum Space actually does (and how this maps)

Inspecting `C:\Program Files\Minisforum Space\resources\assets\dll\minisforum.h`
shows the real DLL surface the app calls through `ffi-napi` + WinRing0. The
relevant hardware functions, and this plugin's Linux equivalent:

| Minisforum Space (Windows, via minisforum.dll) | MiniSpace (Linux/Omarchy) |
|---|---|
| `getThermalMode()` / `setThermalMode()` - Quiet/Balance/Performance | `minispace-mode.sh` - any number of named profiles (see below), each driving `ryzenadj` (STAPM/fast/slow/Tctl) + amd-pstate EPP |
| `changeDisplayFrequency()` | folded into the same switch: each profile also carries a target Hz, applied via `minispace-refresh.sh` + `hyprctl` |
| `getCputemp()` | `minispace-stats.sh` reading `k10temp`/`zenpower` hwmon |
| `getCpuUsage()` | derived from two `/proc/stat` samples |
| `getMemoryUsage()` | `/proc/meminfo` |
| `getSystemDiskFree/All()` | `df /` |
| `getFanSpeed()` | hwmon `fan1_input` if the board exposes one (often doesn't - see Limitations) |
| `getScreenBrightness()` / `setScreenBrightness()` | `minispace-brightness.sh` via `brightnessctl` |
| `getComputerModel/Name/Serial()` | DMI (`/sys/class/dmi/id/*`) |

## Profiles

Stock Minisforum Space only ever gives you 3 fixed presets. This plugin ships 7, each
pairing a TDP target with a display refresh rate - mirroring what the stock firmware
itself does (Performance mode bumps the V3's screen to 165Hz; lower modes drop it to
60Hz to save battery):

| Profile | TDP | Target Hz |
|---|---|---|
| Silent | 12W | 60Hz |
| Quiet | 15W | 60Hz |
| Balanced | 18-22W (slow/stapm/fast spread, not a flat number) | 60Hz |
| Performance | 28W | 165Hz |
| Boost | 35W | 165Hz |
| Turbo | 40W | 165Hz |
| Max | 45W | 165Hz |

28W is where stock Minisforum Space tops out (its "Power Premium" mode) - Boost/Turbo/Max
go past that into community `ryzenadj` territory. For context: the GPD Win Max 2 (same
8840U chip, bigger laptop-class cooler) ships factory presets up to 40W "Turbo" and calls
54W (the hard SMU ceiling) "runs hot." Nothing here pushes past 45W by default, deliberately
staying under that ceiling given the V3 tablet's smaller cooler.

The Quiet/Balanced/Performance Hz values aren't a guess - they're read straight out of
`%APPDATA%\minisforum_space\logs\main.log` on the real Windows install, which logs every
`setThermalMode`/`changeDisplayFrequency` call the stock app ever made. Checked 8+ months
of that history: Quiet and Balance both consistently drove the screen at 60Hz, and only
Performance ever triggered 165Hz - never the other way around. Boost/Turbo/Max have no
stock equivalent to check against, so 165Hz there is a judgment call, not a confirmed fact.

**These live in `profiles.json`**, not the plugin settings panel (a list of multi-field
records doesn't fit Omarchy's flat settings schema well). Edit wattages, labels, add/remove
tiers, or change the Hz per profile by dropping your own copy at
`~/.config/minispace/profiles.json` - it takes precedence over the bundled one, so
`omarchy plugin update` pulling a fresh copy of the plugin's files won't overwrite your
edits. Format:

```json
[
  { "key": "quiet", "label": "Quiet", "watts": 15, "maxHz": 60 },
  { "key": "balanced", "label": "Balanced", "wattsSlow": 18, "wattsStapm": 20, "wattsFast": 22, "maxHz": 90 }
]
```

`watts` is shorthand for stapm = slow = watts, fast = watts \* 1.2. Use `wattsSlow` /
`wattsStapm` / `wattsFast` instead when you want to set them independently (as the
Balanced tier does, to actually span a range rather than hold one number). `maxHz: 0` or
omitted skips the refresh-rate step for that profile. An optional `epp` field
(`power` / `balance_power` / `balance_performance` / `performance`) overrides the
automatic watts-based guess.

**Deliberately not reproduced:** the rest of `minisforum.h` is a Windows PC-manager
grab-bag unrelated to Minisforum's own hardware - startup-app manager, installed-software
uninstaller, recycle-bin/Downloads cleaner, Windows Security Center queries, night-light
toggle, Windows Update launcher. None of that is Minisforum-specific; Omarchy/Arch already
have their own tools for the equivalents (systemd user services, `pacman -Rns`, `trash-cli`,
etc.), so bolting them onto this plugin would just be duplicate, worse versions. Say if you
want any of these added anyway.

## Why ryzenadj instead of the same EC trick Minisforum uses

`setThermalMode()` writes a mode byte straight to the embedded controller through
WinRing0 (raw I/O ports), which is how the fan curve and TDP shift together in lockstep
on Windows. The exact port/value table is proprietary and wasn't traced here (would need
an API-monitor/EC trace on the Windows side). `ryzenadj` reaches the same practical result
on Linux - it's the standard tool Linux handheld/APU power tools (Bazzite, ChimeraOS, HHD)
use for exactly this - but it only controls SMU power limits, not whatever separate fan
curve the EC may apply per mode. Net effect: TDP behavior should track Minisforum Space
closely; fan-noise behavior per mode may differ since that's firmware-side and untouched.

## Install

1. Dependencies: `ryzenadj` (AUR: `ryzenadj-git`), `brightnessctl`, `jq` (reads
   `profiles.json` and talks to `hyprctl`). `pacman -S brightnessctl jq` / install
   ryzenadj from the AUR.
2. `modprobe msr` if ryzenadj complains about MSR access (and add `msr` to
   `/etc/modules-load.d/` to persist it).
3. `omarchy plugin add <this repo's git URL> --enable` (push this folder to a git repo
   first - that's the entire Omarchy distribution mechanism, no build step).
4. Switching profiles calls `pkexec ryzenadj ...` once per switch, so a polkit prompt
   appears the first time (or every time, depending on your agent's caching). To make
   switches passwordless, either:
   - `sudo setcap cap_sys_rawio+ep "$(command -v ryzenadj)"` (simplest), or
   - add a scoped polkit rule for `pkexec` + the exact `ryzenadj` path.

## Known gaps / things to check on real hardware

- **Fan RPM** will likely show "n/a on this board" - Minisforum doesn't expose it through
  standard Linux hwmon as far as this draft could verify. If `sensors` on your box shows a
  fan channel under a different hwmon name, add it to the sensor-detection loop in
  `minispace-stats.sh`.
- **TDP wattages** in the default `profiles.json` are reasonable guesses for an 8840U, not
  Minisforum's actual firmware curve - tune them (or add/remove profiles) via
  `~/.config/minispace/profiles.json`.
- **Per-profile refresh rate** assumes a single/focused-monitor setup and picks it up via
  `hyprctl monitors -j`; verify the reported mode string matches what your panel supports.
- QML here mirrors the real `qs.Commons`/`qs.Ui` component names seen in two shipped
  plugins (`Panel`, `WidgetButton`, `KeyboardPanel`, `Button`, `PanelSeparator`,
  `PanelSectionHeader`) but wasn't checked against a live Quickshell instance - if any of
  those component names or property signatures have since changed, expect load errors
  that are quick to fix by diffing against `joamag/omarchy-plugins`.
