# MiniSpace - project notes for Claude

Omarchy bar-widget plugin: a Minisforum Space-style power-mode switcher and
hardware dashboard. Written for and live-tested on a Minisforum V3 tablet
(AMD Ryzen 7 8840U "Hawk Point"), but most of it isn't actually V3-specific -
see README Portability before assuming a feature is hardware-locked.

Repo: https://github.com/heartlandtechforge/omarchy-minispace (public, owner's
own account). Read the live README and code before acting on anything below -
this file is context, not a substitute for checking current state.

## Current status

- **Marketplace submission open**: omacom/omarchy-plugin-marketplace#16994.
  Labels so far: `validated`, `needs-fixes`, `security-review-required`.
  Automated validation passed; automated security baseline came back
  `review-required` (expected - pkexec, AUR installs, service file). A human
  reviewer (`HANCORE-linux`) found real issues against commit `b19504c`;
  the High/Medium ones directly in `minispace-mode.sh` were fixed in
  `775311d`. The pinning finding (unpinned AUR/kernel-module installs,
  privileged files installed straight from the mutable checkout) went
  through **two rounds**: version 0.9.0 (tag `v0.9.0`) pinned `ryzenadj` to
  the stable AUR package, built `ryzen_smu` from one SHA-verified upstream
  commit via DKMS bypassing AUR entirely, added an embedded-SHA256 check to
  `fan/minispace-fan-setup.sh` before its privileged installs, and pointed
  README's/`install.sh`'s own documented one-liner at a tagged release
  instead of mutable `main`. The reviewer re-reviewed that commit fast and
  found two more real issues, now also fixed (version 0.9.1, tag `v0.9.1`):
  - **TOCTOU in `fan-setup.sh`**: it checked `$HERE/minispace-fand.{py,service}`
    then separately re-opened the same mutable path to copy it - a window
    where the checkout could change between check and use. Fixed by staging
    both files into a root-owned `mktemp -d` once, verifying *those* staged
    copies, and installing only from the staged copies from then on.
  - **Remove-before-verify ordering in `install.sh`**: it removed the
    existing `ryzenadj-git`/`ryzen_smu-*-git` packages *before* confirming
    the replacements actually built - a failed download or `dkms build`
    could've left neither the old nor the new package working. Fixed by
    reordering: build+verify the replacement completely (via a direct AUR
    clone + `makepkg` for ryzenadj, `dkms add`/`build` without `install` for
    ryzen_smu) *before* removing anything old; only remove the old package
    once the new one is confirmed built.
  - The reviewer also noted (not yet fixed, and may not be fully fixable
    within Omarchy's plugin model): `fan-setup.sh` is still *run* as root
    straight from the mutable checkout, so checksum-verifying the files it
    installs doesn't protect against someone editing `fan-setup.sh` itself
    (e.g. its own pinned hashes) before `sudo` runs it. This is the same
    trust boundary the whole plugin already has - Omarchy's own
    `omarchy plugin add` prompt already warns plugins "run as arbitrary,
    unsandboxed code" - and there's no plugin-signing mechanism in the
    ecosystem to lean on. Mentioned honestly rather than claimed fixed.
  The reviewer re-reviewed `41b6c1e` (v0.9.1) fast too and found two more
  **Medium** issues, now also fixed (version 0.9.2, tag `v0.9.2`):
  - **The AUR `ryzenadj` recipe itself was unpinned**: `install.sh` cloned
    `aur.archlinux.org/ryzenadj.git` at whatever HEAD happened to be, not a
    fixed commit - the PKGBUILD recipe is just as much a moving target as
    an unpinned source tarball. Fixed by checking out one specific full
    commit SHA (`3534651be...`, confirmed its PKGBUILD builds pkgver
    0.19.0-1, the version this script has always targeted), same
    pin-by-SHA pattern as `ryzen_smu`.
  - **Package/module replacement still isn't one atomic transaction**:
    even with build-before-remove (v0.9.1), the actual swap is still two
    separate steps (`pacman -R` old, then `pacman -U`/`dkms install` new)
    - a failure in the second step leaves neither working. Investigated
    pacman's own flags first (`pacman -U --help`, no `--ask`/equivalent in
    this pacman version - its automatic conflict-removal prompt only has
    a refuse-by-default choice under `--noconfirm`, no way to make it one
    transaction without an interactive answer) before concluding a single
    transaction genuinely isn't available here. Added a tested rollback
    instead: the ryzenadj swap now caches the old package's exact
    name+version+arch before removing it and restores it from pacman's
    package cache if the new install fails. The ryzen_smu dkms swap gets a
    clear, actionable error pointing at `dkms status`/`journalctl` instead
    - full auto-rollback there would mean rebuilding and reinstalling the
    whole old AUR package after its dkms entry is already gone, which is
    a much bigger surface for a very low-probability failure (`dkms
    install` at that point is just a file copy + depmod, not a network
    fetch). Documented this trade-off plainly rather than overclaim a
    rollback that doesn't really exist for that one step.
  Not yet reported back to the issue - check it for new comments/labels
  before assuming this status is current.
  - One loose end found live-testing this on the real V3: right after the
    DKMS rebuild, `ryzenadj -i`'s compatibility check sometimes doesn't
    report success for several seconds (fixed with a ~12s retry loop in
    `install.sh`), and twice it didn't recover within that window during a
    full scripted run, yet recovered instantly every time it was tested in
    isolation (fresh reload, or the exact dkms-rebuild sequence replayed by
    itself). Given this environment's independently-confirmed, unrelated
    `pkexec`/`sudo` flakiness (reproduced the same session with bare
    `pkexec echo` timing out repeatedly), this looks like the same
    pre-existing intermittency rather than a real bug in the pinning logic -
    but it wasn't nailed down with full certainty, so if a `ryzen_smu`
    "not compatible" report ever comes in from a real install, look here
    first rather than assume it's new.
- **Two features are implemented but never run on real hardware**, and both
  say so loudly at runtime and in the README (Known gaps):
  - Intel/RAPL TDP backend (`minispace-mode.sh`, `cpu_vendor`/`intel` branch) -
    reasoned from the standard `intel-rapl` powercap interface, dry-run
    tested against a faked sysfs tree, never on a real Intel chip.
  - V3SE fan support - deliberately *excluded*, not just untested:
    `fan/minispace-fand.py`'s `SUPPORTED` allowlist is exact-DMI-match only,
    because the V3SE is a different CPU generation and display panel from
    the V3, both signs its EC differs too. Don't add it to `SUPPORTED`
    without someone who actually owns a V3SE confirming the EC command set
    - sending unverified EC commands is how you brick a fan controller.
  Don't claim either works without a real report; both README sections ask
  anyone with the hardware to open an issue with results either way.

## Established patterns - follow these, don't re-derive them

- **Never claim a hardware finding without a controlled test.** This
  codebase has one real self-correction in its history (an `apu-skin-temp`
  claim made from an invalid idle-vs-loaded comparison, caught and fixed by
  re-testing under matched conditions). Always compare like-for-like before
  writing a finding into the README.
- **User-editable JSON (`profiles.json`, `displays.json`) is untrusted input
  at the point it reaches a privileged command.** `minispace-mode.sh` builds
  a `pkexec bash -c "..."` string from profile values; a reviewer found
  `$epp` was going in unquoted (fixed: validated against the fixed set
  `energy_performance_preference` actually accepts, rejected otherwise,
  *before* it reaches pkexec). Any new privileged-command field needs the
  same treatment: validate at the boundary, don't trust that upstream data
  is well-formed just because it's normally generated by this script.
- **Don't trust PATH when resolving a binary that's about to run as root.**
  `ryzenadj_bin` must resolve to the literal `/usr/bin/ryzenadj` (confirmed
  that's genuinely where the AUR package installs it), not whatever
  `command -v` finds first.
- **Use `mktemp` for anything a privileged subprocess writes to, never a
  fixed `/tmp/...` path** - a predictable shared path is a symlink-attack
  surface. Clean up with a `trap ... EXIT`.
- **No curl-pipe-shell.** The marketplace's automated security baseline
  flags `bash <(curl ...)`-style installers. `install.sh` is distributed as
  download-then-inspect-then-run (`curl -o`, `less`, `bash`), not piped.
- **AMD vs. Intel, not "is it Minisforum."** `cpu_vendor()` in
  `minispace-mode.sh` is the actual fork point for TDP control - `ryzenadj`
  for AMD, RAPL powercap sysfs for Intel. EC fan control is the only piece
  gated by an exact board allowlist instead.
- **A private artifact link doesn't belong in public-facing content.** Caught
  once already: a private claude.ai guide link was briefly added to the
  public README before being replaced with inline instructions. Check an
  artifact's share state before linking it anywhere public.
- **Pin to a full git commit SHA, not a branch or AUR `-git` package, when
  something has to be built from a mutable upstream with no stable release -
  and remember the build *recipe* is a separate moving target from the
  upstream *source*.** `install.sh` pins both: `ryzen_smu`'s upstream repo,
  and separately the AUR `ryzenadj` repo's own PKGBUILD (a reviewer caught
  that the recipe clone was unpinned even after the source tarball it
  builds was already checksummed). A full 40-char SHA can only ever resolve
  to one exact tree, which a branch name or tag can't promise. Verify the
  checkout actually landed on the pinned SHA before building, both places.
- **Verify an embedded checksum before any privileged install action**, when
  a root-run script installs files from its own working-copy checkout rather
  than a signed release. `fan/minispace-fan-setup.sh` does this for the two
  files it copies to `/usr/local/lib` and `/etc/systemd/system` - refuses
  before `install -o root` if the live checkout doesn't match the pinned
  SHA256. Re-compute and update the pinned hash whenever those files change.
- **Document the one-liner install URL against a release tag, not `main`.**
  Both `install.sh`'s header comment and README's install command point at
  a tagged release path (currently `.../v0.9.2/install.sh`) so what a user
  reads in `less` before running is guaranteed to be what actually runs -
  `main` can move between the read and the run. Bump the tag in both places
  whenever a new release is cut.
- **Before concluding a tool has no non-interactive option, check its own
  `--help`/docs rather than assume from memory.** Looked for a pacman
  flag to resolve an automatic package-conflict prompt non-interactively
  in one transaction (no `--ask` or equivalent exists in this pacman
  version - confirmed via `pacman -U --help`, not guessed) before settling
  on remove-then-install plus a tested rollback as the honest alternative.
- **When a true single-transaction swap isn't available, add a real
  rollback instead of just claiming the remove-then-install order is
  fine.** `install.sh`'s ryzenadj swap captures the old package's cached
  file path before removing it and restores from pacman's cache if the
  new install fails. Be honest when a rollback genuinely isn't practical
  for a given step (the ryzen_smu dkms swap gets a clear actionable error
  instead, since "rolling back" there would mean rebuilding the whole old
  package after its dkms entry is already gone) rather than overclaiming
  a safety net that doesn't really exist.
- **Check, then use the SAME bytes - never re-open a mutable path a second
  time after checking it.** `fan-setup.sh` originally verified
  `$HERE/minispace-fand.py`'s checksum, then separately re-read `$HERE/...`
  again to install it - a reviewer caught the TOCTOU window between those
  two reads. Fixed by copying into a root-owned `mktemp -d` once, verifying
  *that* staged copy, and installing only from the staged copy afterward.
- **Verify a replacement is fully built before removing what it replaces.**
  `install.sh` originally removed `ryzenadj-git`/`ryzen_smu-*-git` before
  confirming the pinned replacement actually built - a reviewer pointed out
  a failed download or `dkms build` could leave neither working. Now it
  builds-and-verifies first (AUR clone + `makepkg` for ryzenadj, `dkms
  add`/`build` without `install` for ryzen_smu), and only removes the old
  package once the new one is confirmed built.

## Where things live

- `manifest.json` - schema/settings; `Panel.qml` - bar widget + popup;
  `Model.js` - pure data layer; shell scripts do the actual hardware work
  (`minispace-mode.sh` TDP/EPP/refresh/fan dispatch, `minispace-refresh.sh`
  display modes, `minispace-stats.sh` dashboard reads, `minispace-fan.sh` +
  `fan/minispace-fand.py` the optional root fan service).
- `profiles.json` / `displays.json` - user-overridable at
  `~/.config/minispace/*.json`, never touched by `omarchy plugin update`.
- Validate any change with `omarchy plugin validate <this folder>` before
  committing - it's caught nothing yet, but it's cheap and it's what the
  marketplace scan itself runs first.
