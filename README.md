# MiniSpace

An Omarchy bar-widget plugin: a Minisforum Space-style power-mode switcher
and hardware dashboard, written for and tested live on a Minisforum V3
tablet (AMD Ryzen 7 8840U "Hawk Point") on Linux instead of Windows.

Published on the [Omarchy plugin marketplace](https://omarchyplugins.com/plugin.html?id=heartlandtechforge.minispace).

![MiniSpace panel open on a Minisforum V3, showing the Balanced profile active, live CPU/memory/disk/battery stats, per-sensor temperatures, and the display/fan/device rows](https://raw.githubusercontent.com/heartlandtechforge/omarchy-minispace/main/preview.png)

**Most of it isn't actually V3-specific.** The dashboard, TDP profiles
(AMD via `ryzenadj`, Intel via RAPL), and refresh-rate switching are all
generic enough to work on other mini PCs - AMD or Intel, Minisforum or not.
EC fan control is the one genuinely hardware-locked piece, limited by an
explicit allowlist to the exact V3 board it was reverse-engineered on. See
Portability below for the real breakdown of what generalizes and what
doesn't, and Known gaps for what's asked for but not yet verified on other
hardware (a V3SE, an Intel chip).

## What Minisforum Space actually does (and how this maps)

Inspecting `C:\Program Files\Minisforum Space\resources\assets\dll\minisforum.h`
shows the real DLL surface the app calls through `ffi-napi` + WinRing0. The
relevant hardware functions, and this plugin's Linux equivalent:

| Minisforum Space (Windows, via minisforum.dll) | MiniSpace (Linux/Omarchy) |
|---|---|
| `getThermalMode()` / `setThermalMode()` - Quiet/Balance/Performance | `minispace-mode.sh` - any number of named profiles (see below), each driving `ryzenadj` (STAPM/fast/slow/Tctl) + amd-pstate EPP, plus the same EC fan/thermal mode via `minispace-fand` (see Fan) |
| `changeDisplayFrequency()` | folded into the same switch: each profile also carries a target Hz, applied via `minispace-refresh.sh` + `hyprctl` |
| `getCputemp()` | `minispace-stats.sh` reading `k10temp`/`zenpower` hwmon, plus a TEMPERATURES section listing every hwmon sensor (V3: CPU, GPU, SSD, Wi-Fi, System) |
| `getCpuUsage()` | derived from two `/proc/stat` samples |
| `getMemoryUsage()` | `/proc/meminfo` |
| `getSystemDiskFree/All()` | `df /` |
| `getFanSpeed()` | V3: the same EC read, via the optional `minispace-fand` service (see Fan); other boards: hwmon `fan1_input` if exposed |
| `getScreenBrightness()` / `setScreenBrightness()` | `minispace-brightness.sh` via `brightnessctl` |
| `getComputerModel/Name/Serial()` | DMI (`/sys/class/dmi/id/*`) |

## Portability (built for the V3, but most of it isn't V3-specific)

Checked the actual code rather than assume, since this gets asked: most of MiniSpace
works on any Omarchy machine with an AMD Ryzen chip `ryzenadj`/`ryzen_smu` supports,
not just Minisforum hardware. **The real dividing line is AMD vs. Intel, not brand** -
`ryzenadj`/`ryzen_smu` talk directly to AMD's SMU, with no equivalent code path for
Intel's RAPL/MSR-based power limits, so TDP profiles simply don't apply to an Intel
machine regardless of who made it. A Ryzen mini PC from any other vendor - a
Minisforum UM-series box, a Beelink SER-series, a GMKtec, whatever - is the relevant
comparison, not "is it a Minisforum."

- **Stats dashboard** (CPU/GPU/SSD/Wi-Fi/battery temps, mem, disk, brightness): reads
  generic `/proc`/`/sys`/hwmon. Nothing V3-specific, nothing AMD-specific either -
  works on an Intel mini PC too.
- **TDP profiles** (`minispace-mode.sh`): on AMD, standard SMU registers via
  `ryzenadj` (stapm/fast/slow-limit, tctl-temp), not Minisforum-specific at all - e.g.
  the Minisforum UM790 Pro's Ryzen 9 7940HS ("Phoenix") is one of `ryzenadj`'s
  better-supported chips, arguably more so than the V3's own 8840U. The wattage
  numbers in `profiles.json` are tuned to the 8840U's envelope - edit
  `~/.config/minispace/profiles.json` (the existing user-override path) for a
  different chip's TDP range; no code change needed. On Intel, the same profiles
  instead drive RAPL's PL1/PL2 power budget through the standard `intel-rapl`
  powercap sysfs interface (stapm &rarr; PL1, fast &rarr; PL2 - Intel's 2-tier model
  has no third "slow" tier, and there's no generic writable thermal-floor equivalent
  to `tctl-temp`, so neither is used there) - mainlined, no out-of-tree driver needed,
  unlike `ryzen_smu`. **Unverified on real Intel hardware** - reasoned from the
  standard kernel interface and dry-run tested against a faked powercap tree, never
  run on an actual Intel machine. CPU vendor is auto-detected from `/proc/cpuinfo`; if
  you try this on Intel, it prints a note on every switch as a reminder this path is
  unverified, and would appreciate [a report](https://github.com/heartlandtechforge/omarchy-minispace/issues/new)
  either way.
- **Refresh-rate switching**: `minispace-refresh.sh` only applies a custom modeline
  when the connected panel matches a `displays.json` entry (currently just the V3's
  exact panel, matched by its EDID string). Anywhere else, it already falls back to
  Hyprland's own natively-advertised modes - no error, no V3 assumption baked in.
  `maxHz` in a profile can also be the sentinel `"max"` instead of a literal number
  (used by Performance/Gaming·165Hz/Max) - resolved fresh on every switch to *this*
  monitor's own highest currently-available rate via `minispace-refresh.sh set max`,
  so those profiles adapt automatically to whatever panel is actually connected
  instead of assuming 165Hz. The panel's `switchRefreshRate` setting (default on) lets
  you disable refresh-switching entirely if you don't want profile switches touching
  the display at all - TDP and EC fan mode still switch either way. All of this
  assumes the device has its own integrated panel, like the V3's tablet screen - on a
  desktop-style mini PC with no built-in display (a UM790 Pro, most NUC-style boxes),
  there's no "device's own panel" to match, so this feature is closer to a no-op:
  mechanically harmless, just not very useful when you're driving an external monitor.
- **EC fan control** (`minispace-fand`): the one genuinely hardware-locked piece -
  talks to the V3's embedded controller using command bytes reverse-engineered from
  Minisforum's own Windows DLL. Other Minisforum models almost certainly have a
  different EC command set - **including the V3SE**, despite the name, see Known gaps
  - so this won't work on them, or on non-Minisforum hardware; it's an explicit
  DMI-checked whitelist, not a guess, and refuses cleanly on anything not on it. A
  desktop-style mini PC plausibly exposes fan RPM through a plain Super I/O chip over
  standard `hwmon` instead of a bespoke vendor channel like the V3's - the dashboard's
  existing hwmon fallback (see Stats dashboard above) would just work there, no code
  needed - but that's unverified on any specific model; check your own box's
  `sensors`/`fan1_input` output rather than assume either way.
  Already degrades gracefully (see Fan) - if the service isn't there or doesn't
  respond, the dashboard just omits fan RPM/EC mode, nothing breaks. Extending this to
  another model needs someone with that actual hardware to reverse-engineer its EC
  command set the same way (pull apart that board's Minisforum Space DLL, or sniff the
  EC port traffic directly) - not something solvable generically without the hardware
  in hand.

## Profiles

Stock Minisforum Space only ever gives you 3 fixed presets. This plugin ships 7, each
pairing a TDP target with a display refresh rate - mirroring what the stock firmware
itself does (Performance mode bumps the V3's screen to 165Hz; lower modes drop it to
60Hz to save battery):

| Profile | TDP | Target Hz | EC fan mode |
|---|---|---|---|
| Silent | 12W | 60Hz | 1 (Quiet) |
| Quiet | 15W | 60Hz | 1 (Quiet) |
| Balanced | 18-22W (slow/stapm/fast spread, not a flat number) | 60Hz | 2 (Balanced) |
| Performance | 28W | `max` (165Hz on the V3) | 3 (Max) |
| Gaming (`boost`) | 35W | `max` (165Hz on the V3) | 3 (Max) |
| Gaming (`gaming60`) | 35W | 60Hz | 3 (Max) |
| Max | 45W | `max` (165Hz on the V3) | 3 (Max) |

`max` is a sentinel, not a hardcoded number - resolved fresh on every switch to
whatever the connected panel's own highest available rate actually is (see
Portability above), so these three adapt to other hardware automatically.

The two **Gaming** profiles are the same 35W TDP/fan curve (what used to be the single
profile labelled "Boost" - the `key` is still `boost`, only the panel label changed),
split by refresh rate rather than wattage. 165Hz isn't an integer multiple of 60fps, so
a game frame-locked at 60fps run on a 165Hz panel gets uneven frame pacing (judder) -
vsync only looks clean when the panel's refresh rate is the frame rate or a whole
multiple of it (60/120/180Hz, not 165Hz). Pick whichever Hz matches what the game
you're playing actually targets; both give identical TDP, so there's no power-tradeoff
in the choice. The panel distinguishes them by its own auto-appended Hz suffix
("Gaming · 60Hz" / "Gaming · 165Hz"), not by the label text, so don't put "60Hz"/"165Hz"
in a profile's `label` field yourself - it'd be shown twice.
Tested live: switches cleanly, `PPT LIMIT FAST`/`SLOW` land on the same exact 42W/35W
for both (unclamped), display confirmed at 59.96Hz for `gaming60` via `hyprctl`.

For reference, the stock app's own V3 table (`productConfigMap` for board `HPPAC`/`V3` in
its renderer bundle) is: Power saving 15W / 60Hz / 2800 rpm, Balance 22W plugged in or
18W on battery / 60Hz / 3800 or 3200 rpm, Performance 28W / 165Hz / 4200 rpm - and it
refuses Performance unless the charger is connected and the battery is above 20%.

28W is where stock Minisforum Space tops out (its "Power Premium" mode) - Boost and Max
go past that into community `ryzenadj` territory. For context: the GPD Win Max 2 (same
8840U chip, bigger laptop-class cooler) ships factory presets up to 40W "Turbo" and calls
54W (the hard SMU ceiling) "runs hot." Sustained limits stop at 45W; note that the
`watts` shorthand sets fast = 1.2x, so Max's short-burst limit is 54W. Add
`"wattsFast": 45` to Max if you want a hard 45W.

### Benchmarks (Minisforum V3, plugged in)

60s of all-core SHA-256 (`openssl speed -multi 16`) per profile, each started below 50C
with the EC fan on Max. "Boost" below is what's now labelled "Gaming · 165Hz" in the
panel (same profile, `key: boost`, renamed when the 60Hz-matched Gaming profile was
added - same TDP/fan curve, so these numbers still apply to both):

| Profile | vs Performance | Avg power | Max temp | Max fan |
|---|---|---|---|---|
| Silent 12W | -28% | 14W | 46C | 3800 rpm |
| Quiet 15W | -23% | 16W | 51C | 4300 rpm |
| Balanced 18-22W | -17% | 19W | 57C | 4700 rpm |
| Performance 28W | - | 30W | 70C | 5900 rpm |
| Boost 35W | +7 to +11% | 36-41W | 81C | 6200 rpm |
| Max 45W | +9 to +12% | 47-48W | 90C | 6900-7200 rpm |

Above ~35W the V3's cooler is the limit: everything from 45W up sits at 88-90C, and
run-to-run variation (3-4%) is as large as the gap between 35W and 46W - in a second run
Boost actually beat Max. A 40W "Turbo" profile was dropped for that reason (+0.5% over
Boost, 8C hotter), and 37W / 46W tested no better. Boost is the practical fast profile;
Max mostly buys heat and fan noise.

**2026-12-05 update, with `ryzen_smu` actually installed:** the above was measured
without any way to read `ryzenadj`'s applied limits back (see the `ryzen_smu` section
above) - everything came from external temp/fan/power observation. With real readback
now working:

- A 165s all-core `stress-ng --cpu 16` run on Max sawtoothed Tctl 67C -> 90C -> ~70C
  repeatedly (hits the 90C `tctl-temp` ceiling, throttles back, climbs again) rather
  than settling flat; `STAPM VALUE` (sustained draw) landed around 44-48W during the
  loaded parts of that cycle - matching the original 47-48W avg-power estimate above
  almost exactly, a good cross-check that the original external-measurement method was
  accurate. Fan topped at 6759rpm, matching the 6900-7200rpm range above.
- Idle reads of `STAPM LIMIT` taken a few seconds apart with nothing else changing
  drifted between 28-34W, which initially looked like AMD's skin-temp-aware power loop
  (`--apu-skin-temp`, default 45C) actively suppressing sustained draw. Tried raising
  it to 50/60/85C under real `stress-ng` load expecting more sustained wattage - got
  identical results each time (STAPM mid-40s, Tctl pegged at 90.2C), including a
  same-conditions re-test back at the 45C default. So under genuine sustained full-core
  load, `apu-skin-temp` makes **no measurable difference** here: Tctl hits its 90C
  ceiling and throttles before the skin-temp loop ever binds. The idle drift above is
  real but isn't a usable lever - it doesn't reflect what happens once the chip is
  actually under load. Max's ~45-48W sustained is governed by `tctl-temp` (die temp)
  and the V3's cooler, full stop; there's no second knob behind it.

The Quiet/Balanced/Performance Hz values aren't a guess - they're read straight out of
`%APPDATA%\minisforum_space\logs\main.log` on the real Windows install, which logs every
`setThermalMode`/`changeDisplayFrequency` call the stock app ever made. Checked 8+ months
of that history: Quiet and Balance both consistently drove the screen at 60Hz, and only
Performance ever triggered 165Hz - never the other way around. Boost and Max have no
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
automatic watts-based guess. An optional `ecMode` (`1` / `2` / `3`) also switches the EC
fan/thermal mode when the profile is applied (needs `minispace-fand`; ignored without it).

**Deliberately not reproduced:** the rest of `minisforum.h` is a Windows PC-manager
grab-bag unrelated to Minisforum's own hardware - startup-app manager, installed-software
uninstaller, recycle-bin/Downloads cleaner, Windows Security Center queries, night-light
toggle, Windows Update launcher. None of that is Minisforum-specific; Omarchy/Arch already
have their own tools for the equivalents (systemd user services, `pacman -Rns`, `trash-cli`,
etc.), so bolting them onto this plugin would just be duplicate, worse versions. Say if you
want any of these added anyway.

## Undervolting (tried, doesn't work on this chip)

Looked into whether Curve Optimizer could push performance further than the TDP/Tctl
ceiling in the Benchmarks section above. Short answer: no, not on the V3's 8840U -
confirmed directly, not assumed.

`ryzenadj` exposes it (`--set-coall`, `--set-coper`, `--set-cogfx` for all-core,
per-core, and iGPU curve offsets respectively), and the encoding risk people worry
about turns out not to matter: `ryzenadj` accepts a plain negative integer on the CLI
(e.g. `--set-coall=-10`) and does the two's-complement packing itself - no manual bit
math needed. The actual problem is upstream of any of that:

```
$ sudo ryzenadj --set-coall=-10
set_coall is rejected by SMU
$ sudo ryzenadj --set-coper=-10
set_coper is rejected by SMU
$ sudo ryzenadj --set-cogfx=-10
set_cogfx is rejected by SMU
$ sudo ryzenadj --enable-oc
set_enable_oc is not supported on this family
```

All four rejected outright by the SMU firmware itself (not a `ryzenadj`/`ryzen_smu`
error - the module is detected and working fine; the SMU is actively declining the
command). amdgpu's OverDrive path (`pp_od_clk_voltage`) is unlocked but only exposes an
SCLK *clock range* (800-2700MHz) - no `OD_VDDGFX_OFFSET`/voltage entry at all, and
2700MHz is already the 780M's stock boost clock, so there's no real headroom hiding
there either.

**This isn't Minisforum-specific.** A OneXFly F1 Pro owner (different OEM, same Ryzen 7
8840U) hit the identical `set_coall is rejected by SMU` error with no resolution found.
By contrast, a newer Ryzen AI HX 370 reportedly accepts `--set-coall` fine (just not
`--set-cogfx`) - so Curve Optimizer support genuinely varies by generation, and Hawk
Point/8840U appears to be one AMD locks out at the SMU level regardless of which OEM
builds the board. No one in the threads checked has a working software undervolt for
this chip. Matches the earlier finding that this platform's firmware (same layer that
blocks a custom BIOS/AGESA) locks out voltage control entirely - not a Linux gap, not
a `ryzenadj` version issue, not fixable from the OS side.

### Every other `ryzenadj` flag, checked

Same question for the rest of `ryzenadj`'s surface: anything else usable beyond what
`profiles.json` already sets (stapm/fast/slow-limit, tctl-temp)? Swept every remaining
flag against the live SMU:

| Flag | Result |
|---|---|
| `--max/min-socclk-frequency`, `--max/min-vcn`, `--max/min-lclk`, `--max/min-gfxclk`, `--max/min-fclk-frequency`, `--vrmgfx-current`, `--psi0-current`, `--psi0soc-current` | rejected - "not supported on this family" |
| `--apu-skin-temp` | accepted, but makes no measurable difference under real load (see Benchmarks) |
| `--skin-temp-limit` | accepted - same STT subsystem as `apu-skin-temp` above, so presumed equally inert; not re-tested since the mechanism it would act through is already shown not to bind before Tctl does |
| `--prochot-deassertion-ramp` | accepted - tested below |

`--min-gfxclk`/`--min-fclk-frequency` were worth trying specifically: the GPU idles at
the bottom of its DPM table (800MHz core / 1200MHz fclk / 800MHz mclk, all out of
higher available states - `cat /sys/class/drm/card*/device/pp_dpm_{sclk,fclk,mclk}`),
and pinning a floor is a known fix for DVFS ramp-up stutter on other Ryzen APU
handhelds. Rejected outright here, so that fix doesn't apply to this chip.

**`--prochot-deassertion-ramp`** (controls how power ramps back up after a
PROCHOT/thermal-throttle event clears - directly relevant, since Max's stress test
shows exactly that cycle: Tctl hits 90C, crashes to a power floor, climbs back) is
accepted by the SMU, so it got an actual before/after test: two matched `stress-ng
--cpu 16` runs from the same ~32-38C starting temp, sampled every 5s, at
`--prochot-deassertion-ramp=0` vs `=60` (its described direction is "higher = tighter
limits after prochot" - note there's no readback for this field and no known stock
value, so this is an A/B between two explicit values, not stock-vs-modified).

| | ramp=0 | ramp=60 |
|---|---|---|
| Time near 90C before crashing | ~25s | ~30s |
| Floor duration at ~20W | ~26s | ~26s |
| Recovery from floor to ~50W+ | ~15s | ~10s |

No consistent difference - if anything ramp=60 recovered slightly *faster*, the
opposite of its documented direction, which points to run-to-run thermal noise rather
than a real effect at these values. Same pattern as `apu-skin-temp`: accepted by the
SMU, but doesn't change measured behavior. Not added to any profile on the strength of
an unproven lever - full stop, this chip's `ryzenadj` surface is just stapm/fast/slow/tctl
(+ VRM current limits) and nothing else, matching the undervolt lockout above.

## Display refresh rate

Each profile button is labelled with the refresh rate it switches the screen to
(e.g. "Performance · 165Hz"), its tooltip spells out the full result (TDP, Hz, fan mode),
and after a switch the panel confirms what was applied. The header shows the screen's
actual current rate.

The **DISPLAY** row has one button per rate `minispace-refresh.sh list` reports for the
focused monitor - **60 / 90 / 120 / 165Hz** on the V3 - for a manual override. The next
profile switch applies that profile's own rate again. Switching only changes the rate;
resolution, position, scale and rotation are preserved.

### Extra refresh rates (90Hz / 120Hz)

The V3 panel (BOE `0x0AD6`) only advertises 60Hz and 165Hz presets, but its EDID declares
a continuous **60-165Hz** range with a fixed **288.754kHz** line rate. So any rate in that
range can be built from the 165Hz timing (785.41MHz pixel clock, 2720 total pixels per
line) by stretching only the vertical front porch:

```
vtotal = 785410000 / 2720 / Hz      90Hz -> 3208 lines, 120Hz -> 2406, 60Hz -> 4813
```

Those timings live in `displays.json`, matched by the monitor description `hyprctl`
reports, with the rates to offer. Add rates (anything 60-165) or another panel by
dropping a copy at `~/.config/minispace/displays.json`. Monitors with no entry use
Hyprland's preset modes. Every listed rate, the native ones included, is applied as a
modeline: Hyprland switches between custom modes fine but won't leave one for a preset
mode through `hl.monitor()` (a `hyprctl reload` restores the configured preset).

Verified live on the V3: 60, 90, 120 and 165Hz all display correctly. Point `maxHz` in
`profiles.json` at 90 or 120 to use them per profile.

## Fan (Minisforum V3)

The V3's fan isn't visible to Linux at all - no hwmon channel, and the ACPI tables only
describe the battery registers of the EC. Minisforum Space reaches it through WinRing0
using a vendor EC channel on I/O ports `0x6C` (command/status) and `0x68` (data), traced
from `minisforum.dll`:

| DLL function | EC command | Meaning |
|---|---|---|
| `getFanSpeed()` | `0xD5` with `0x18`, `0xD5` with `0x19` | RPM low byte, high byte |
| `getThermalMode()` | `0xDE` with `0x04` | returns `0xB0` / `0xB1` / `0xB2` |
| `setThermalMode(n)` | `0xDE` with `n` | 1 power saving, 2 balanced, 3 performance |

Verified live on a V3 (BIOS 1.06): ~3000 rpm idle, and switching mode 3 -> 1 drops the
idle fan from ~2920 to ~2800 rpm. Under a sustained all-core load at the Max profile the
APU reaches 90C and the fan climbs to **~6800 rpm** - far past the 4200 rpm the stock app
lists for Performance.

Confirmed again 2026-12-05 across three separate `stress-ng --cpu 16` runs (logged
alongside the undervolt/prochot-ramp testing above): fan RPM tracked Tctl's
throttle-crash-recover sawtooth almost exactly in lockstep, climbing within a few
seconds of each Tctl rise and dropping just as fast on each crash - direct live
confirmation that the EC fan curve is reading real-time temperature, not some slower
averaged value. Peaked at 6845rpm across those three runs (5400-6845rpm range
overall); consistent with the ~6800rpm figure here, though a bit under the Benchmarks
table's 6900-7200rpm upper bound - plausibly just needs a longer heat-soak than these
~100-165s runs gave it, not a correction, so both figures are left as measured.

**There is no fixed "100%" fan command.** Each EC mode is a temperature curve; Performance
(mode 3, the **Max** button) is the most aggressive one the firmware has, reaching full
speed (~6800 rpm) when the APU is hot. That's what "full speed" in the Windows app was:
Performance mode plus its 28W power limit heating the chip up. Pair the Max fan mode with
the Performance (or higher) profile to get the same result here.

Port I/O needs root, so this is an optional system service:

```
sudo fan/minispace-fan-setup.sh install     # or: uninstall
```

- `minispace-fand` is copied to `/usr/local/lib/minispace/` (root-owned) - a root service
  never runs a file from the user-writable plugin folder.
- It is the only process that talks to the vendor EC channel, once a second, and
  publishes `/run/minispace/fan_rpm`, `/run/minispace/ec_mode` and
  `/run/minispace/battery_temp` for the widget.
- **Battery temperature** comes from the standard ACPI EC: the DSDT's `TMPL`/`TMPH`
  battery field at offset `0x7A` (little-endian, tenths of a kelvin; verified rising
  from 32.9C to 36.4C after sustained load). It's read through the kernel's `ec_sys`
  debugfs file, which goes through the kernel EC driver and its lock, so it never races
  the kernel's own EC traffic. Setup loads `ec_sys` read-only (`write_support=0`) now and
  at boot (`/etc/modules-load.d/minispace-ec_sys.conf`); uninstall removes that.
- Mode changes go through `/run/minispace/fan_request`, owned by the installing user and
  accepting only `1`, `2` or `3`, so the Fan buttons and profile switches need no password.
- The unit is sandboxed to `/dev/port` (`CAP_SYS_RAWIO`, plus `CAP_CHOWN` for the request
  file), with no network and no access to home directories.
- It refuses to run on anything but a Minisforum V3 (DMI check): other models may use a
  different EC command set, and guessing at EC commands is how you brick a fan controller.

## Install

`install.sh` installs every dependency and adds the plugin in one pass - official-repo
packages, `ryzenadj` from a stable checksummed AUR release, `ryzen_smu` built from one
pinned upstream commit (see below - not an AUR package at all, and not the mutable
`-git` forks older versions of this script used), kernel module load + persistence
across reboots. Safe to re-run.

**Quick install**, if you're fine trusting this script sight-unseen (it needs `sudo`
and builds a kernel module, so know what that means for your system):

```
bash <(curl -fsSL https://raw.githubusercontent.com/heartlandtechforge/omarchy-minispace/v0.9.10/install.sh)
```

**Recommended: read it first.** Same script, but fetched to a file so you can look it
over before anything runs - worth doing for anything that uses `sudo`, the same as you
would for any other installer:

```
curl -fsSL https://raw.githubusercontent.com/heartlandtechforge/omarchy-minispace/v0.9.10/install.sh -o /tmp/minispace-install.sh
less /tmp/minispace-install.sh   # read it
bash /tmp/minispace-install.sh
```

Both fetch the script from a tagged release rather than the `main` branch, so what you
run (or read in `less`) is guaranteed to be what actually runs, even if `main` has
moved on by the time you run it. Use the latest release tag, not necessarily
`v0.9.10` - check
[the repo's tags](https://github.com/heartlandtechforge/omarchy-minispace/tags).

Or by hand:

1. Dependencies: `ryzenadj` (AUR, stable release package - not `ryzenadj-git`),
   `ryzen_smu` (built from a pinned upstream commit via DKMS - see below),
   `brightnessctl`, `jq` (reads `profiles.json` and talks to `hyprctl`).
   `pacman -S brightnessctl jq` / install `ryzenadj` from the AUR / build `ryzen_smu`
   per the steps in `install.sh`.
2. `modprobe msr ryzen_smu` (and add both to `/etc/modules-load.d/` to persist them
   across reboots).
3. `omarchy plugin add <this repo's git URL> --enable` (push this folder to a git repo
   first - that's the entire Omarchy distribution mechanism, no build step).
4. Switching profiles calls `pkexec ryzenadj ...` once per switch, so a polkit prompt
   appears the first time (or every time, depending on your agent's caching). To make
   switches passwordless, either:
   - `sudo setcap cap_sys_rawio+ep "$(command -v ryzenadj)"` (simplest), or
   - add a scoped polkit rule for `pkexec` + the exact `ryzenadj` path.
5. Optional, V3 only: `sudo fan/minispace-fan-setup.sh install` for fan RPM and the
   Quiet / Balanced / Max fan buttons (see Fan). That script verifies the two files it
   installs as root against a pinned checksum before touching anything privileged.

### Why `ryzen_smu` is a real dependency, not an optional nice-to-have

Without it, `ryzenadj` falls back to reading raw `/dev/mem` directly - which current
kernels block outright (`CONFIG_STRICT_DEVMEM=y` / `CONFIG_IO_STRICT_DEVMEM=y`, true on
Omarchy's kernel, independent of Secure Boot/lockdown state). Writes to set a profile's
TDP still go through and silently appear to work; `ryzenadj -i` just can't read
anything back, so there's no way to confirm a profile actually applied, and the panel
can never show real wattage.

There's no stable, versioned AUR package for it - only `-git` forks that track
whatever a maintainer's upstream HEAD happened to be at build time, which is exactly
the unpinned-kernel-module problem a marketplace security reviewer flagged
(omacom/omarchy-plugin-marketplace#16994). `install.sh` bypasses AUR for this one
package: it clones [amkillam/ryzen_smu](https://github.com/amkillam/ryzen_smu), checks
out one specific full commit SHA, verifies the checkout actually landed on that exact
commit, and only then builds and installs it via DKMS. A full SHA is itself the
integrity check - git's content-addressing means that string can only ever resolve to
that one source tree, unlike a branch or tag name someone could move. (Earlier
versions of this script used a `ryzen_smu-dkms-git` AUR package and warned about a
second, incompatible fork, `ryzen_smu_vermeer_phoenix-git` - that whole trap no longer
applies, since neither fork is used anymore.) If `sudo ryzenadj -i` doesn't print
"detected compatible ryzen_smu kernel module" as its first line after installing,
something's wrong - a fresh module load occasionally takes a few seconds for its sysfs
attributes to settle, so `install.sh` retries that check for up to ~12s before warning.

### Remove

```
omarchy plugin remove heartlandtechforge.minispace
```

That removes the plugin itself; it doesn't touch what it installed outside the plugin
folder. If you ran the optional fan service (step 5 above), remove it *first* - it's a
root systemd service, not something `omarchy plugin remove` knows about, so do this
before removing the plugin folder out from under it:

```
cd ~/.config/omarchy/plugins/heartlandtechforge.minispace
sudo ./fan/minispace-fan-setup.sh uninstall
```

This stops and disables `minispace-fand.service`, and removes
`/usr/local/lib/minispace`, `/etc/minispace`, and the `ec_sys` module-load config it
added.

The `ryzenadj` AUR package, the `ryzen_smu` DKMS module `install.sh` builds directly
(not an AUR package - see above), and official-repo packages (`jq`, `brightnessctl`)
are left in place - they're general system packages, not plugin files, and removing
them isn't part of removing the plugin. Uninstall them yourself if you want them gone
too: `yay -R ryzenadj`, `sudo dkms remove ryzen_smu/d298366 --all && sudo rm -rf
/usr/src/ryzen_smu-d298366`, `sudo pacman -R jq brightnessctl`.

## Known gaps / things to check on real hardware

- **Fan on other Minisforum models, including the V3SE**: `minispace-fand` checks
  `sys_vendor`/`product_name` via DMI and only runs on an exact `("Micro Computer (HK)
  Tech Limited", "V3")` match - every other board, including the V3SE, falls back to
  hwmon `fan1_input` (which usually isn't there either). This is deliberate, not an
  oversight: the V3SE looks like a trim of the same tablet but is actually a different
  CPU generation (7735U "Rembrandt" vs. this board's 8840U "Hawk Point") with a
  different display panel, both signs its EC firmware differs too - sending this
  board's EC commands to unverified hardware is how you brick a fan controller, so it
  refuses rather than guesses. If you own a V3SE and want to help extend this, the log
  (`journalctl -u minispace-fand`) now says so explicitly instead of a generic
  "unsupported board".
- **Untested on an actual V3SE, full stop.** Everything in Portability about the
  dashboard, TDP profiles, and refresh-rate fallback working on non-V3 hardware is
  reasoned from reading the code and the V3SE's known specs, not from running it on
  one - nobody has actually booted this plugin on a real V3SE yet. If you own one and
  are willing to try it - ideally by booting Omarchy's installer in its live/test mode
  (press Space at the welcome screen) rather than on your main install, which runs the
  full desktop without writing to any disk at all - please
  [open an issue](https://github.com/heartlandtechforge/omarchy-minispace/issues/new)
  with what worked and what didn't, plus the output of
  `cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name`. That's the one
  thing blocking real V3SE support (fan control especially) - once there's real data
  instead of a guess, a fix gets made.
- **Untested on an actual Intel machine, full stop.** The Intel/RAPL TDP-profile path
  (see Portability) is built from the standard `intel-rapl` powercap interface and
  dry-run tested by faking that sysfs tree, not from running it on a real chip - it
  may well have a wrong assumption in it somewhere (a locked RAPL domain, a platform
  that exposes it differently, PL2 behaving oddly on a given firmware). It prints an
  "unverified" note on every switch on Intel as a reminder. If you try it, please
  [open an issue](https://github.com/heartlandtechforge/omarchy-minispace/issues/new)
  with what happened either way - this is exactly the kind of thing that's cheap to
  get wrong on hardware nobody's tested it on.
- **TDP wattages**: Performance (28W) and Quiet (15W) match the stock V3 table; Balanced's
  18-22W spread brackets stock's 18W (battery) / 22W (plugged in). Tune them (or
  add/remove profiles) via `~/.config/minispace/profiles.json`.
- **Passwordless profile switching**: `minispace-mode.sh` runs `pkexec bash -c ...` (one
  prompt covers ryzenadj and the EPP write), so the `setcap`/polkit tips above don't
  actually remove that prompt yet.
- **Per-profile refresh rate** assumes a single/focused-monitor setup and picks it up via
  `hyprctl monitors -j`; verify the reported mode string matches what your panel supports.
- QML here mirrors the real `qs.Commons`/`qs.Ui` component names seen in two shipped
  plugins (`Panel`, `WidgetButton`, `KeyboardPanel`, `Button`, `PanelSeparator`,
  `PanelSectionHeader`) but wasn't checked against a live Quickshell instance - if any of
  those component names or property signatures have since changed, expect load errors
  that are quick to fix by diffing against `joamag/omarchy-plugins`.
