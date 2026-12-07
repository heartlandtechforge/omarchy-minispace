# Desktop support plan (`desktop` branch)

Goal: one MiniSpace plugin for the V3, other mini PCs and desktops. The V3
must behave exactly as it does today.

Test desktop: Intel i5-14600K, ASRock Z790 Taichi, Radeon RX 6800-class GPU,
three external monitors, no battery, no backlight.

## Rules

- Detect features, not form factor. Show a control only if the hardware has it.
- The V3 keeps its watt values, fan service, display timings and panel layout.
- The plugin ID and name do not change.
- No power limit is ever set above what the firmware set at boot.
- Nothing is merged to `main` until it passes on both the desktop and the V3.

## Findings

| # | Finding | Where |
|---|---------|-------|
| 1 | CPU temp falls back to the first sensor (an SSD) on Intel | `minispace-stats.sh` |
| 2 | Temperature list is capped at 12, so per-core entries push out the CPU package temp | `minispace-stats.sh`, `Model.js` |
| 3 | `install.sh` builds the AMD tools without checking the CPU | `install.sh` |
| 4 | With no backlight, `brightnessctl` picks a keyboard LED; Dimmer/Brighter would act on it | `minispace-stats.sh`, `minispace-brightness.sh` |
| 5 | Profiles are 12-45W; this CPU is rated 125W and set to 181W by firmware | `profiles.json` |
| 6 | Intel writes ignore failures, so a locked limit still reports success | `minispace-mode.sh` |
| 7 | Any stderr output, including informational notes, shows as a red error | `Panel.qml` |
| 8 | Fan buttons and "needs fan service" show on boards that can never use them | `Panel.qml` |
| 9 | Fan setup installs the service and loads `ec_sys` on any board; only the daemon checks the board | `fan/minispace-fan-setup.sh` |
| 10 | README says both that Intel has an RAPL path and that it has none | `README.md` |
| 11 | README offers `bash <(curl ...)`, which `CLAUDE.md` says not to do | `README.md` |
| 12 | IPC `version()` returns 0.7.1; the manifest says 0.9.10 | `Panel.qml` |

## Phases

Each phase is one commit and can be tested on its own.

### 1. Read-only fixes (no root, no hardware writes)

- CPU temp: `k10temp`/`zenpower`, then `coretemp` "Package id 0". If neither
  exists, `acpitz`, else show nothing. (1)
- Temperatures: one CPU entry on Intel, no per-core rows; friendly names for
  memory and network sensors. (2)
- Brightness: use `-c backlight` for both read and write. (4)
- Panel: hide brightness, Dimmer/Brighter and the fan section when absent;
  hide the DISPLAY row when there is only one rate. Keyboard navigation must
  cope with an empty action list. (8)

Check: panel shows the real CPU temp and no dead controls.

### 2. Installer safety

- `install.sh`: detect the CPU vendor. Intel installs `jq` and
  `brightnessctl` and adds the plugin, with no AUR build and no kernel
  module. AMD path unchanged. (3)
- Fan setup: refuse to install on unsupported boards. (9)

Check: run the Intel path here; read through the AMD path diff; re-run on V3.

### 3. Desktop power profiles (writes to hardware)

- Profile source, first match wins: the user's
  `~/.config/minispace/profiles.json`; Intel non-V3: new
  `profiles-intel.json`; otherwise the current `profiles.json`.
- Intel profiles are percentages of the CPU's rated power
  (`constraint_0_max_power_uw`), clamped to the boot values:

  | Profile | Rule | On the test CPU |
  |---------|------|-----------------|
  | Quiet | 50% of rated | about 63W |
  | Balanced | 75% of rated | about 94W |
  | Stock | rated power, firmware burst | 125W, bursts 181W |
  | Performance | firmware boot values | 181W |

- Before the first write after each boot, save the firmware's PL1, PL2 and
  energy preference, keyed by boot ID. Performance restores them.
- Read limits back and report failure if they did not apply. (6)
- Show notes as notes and errors as errors. (7)
- Check how the energy preference interacts with `power-profiles-daemon`,
  which also writes it.

Check: switch each profile, read the limits back, run a short all-core load,
compare package power and temperature, then confirm Performance and a reboot both
return 181W.

### 4. Docs and release

- README: desktop section, Intel instructions, fix items 10 and 11.
- Manifest description mentions desktops; version 0.10.0; fix item 12.
- Retest on the V3: every profile, fan modes, refresh rates, brightness,
  battery.
- Merge, tag, update the install URL. The marketplace approval covers only
  the reviewed snapshot, so expect another review.

## Testing without touching the published plugin

Copy the branch into
`~/.config/omarchy/plugins/heartlandtechforge.minispace` and enable it.
`omarchy plugin add` would fetch `main`, not this branch. Do not run
`install.sh` here before phase 2.

## Open questions

- AMD desktop CPUs: `ryzenadj` mostly targets mobile chips. Until someone can
  test one, leave behaviour unchanged and say so in the README.
- Motherboard fan speed: loading `nct6775` may expose it (read-only display,
  not verified on this board). No desktop fan control in this release.
- External monitor brightness (`ddcutil`): a later release.

Remove this file before merging to `main`.
