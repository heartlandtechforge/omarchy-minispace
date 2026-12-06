# MiniSpace - project notes for Claude

Omarchy bar-widget plugin: a Minisforum Space-style power-mode switcher and
hardware dashboard. Written for and live-tested on a Minisforum V3 tablet
(AMD Ryzen 7 8840U "Hawk Point"), but most of it isn't actually V3-specific -
see README Portability before assuming a feature is hardware-locked.

Repo: https://github.com/heartlandtechforge/omarchy-minispace (public, owner's
own account). Read the live README and code before acting on anything below -
this file is context, not a substitute for checking current state.

## Current status

- **Published and approved**: omacom/omarchy-plugin-marketplace#16994.
  Live at https://plugins.omarchy.org/plugin.html?id=heartlandtechforge.minispace
  (the old `omarchyplugins.com` link 301-redirects here now - update bookmarks).
  Final labels: `submission`, `validated`, `listed`, `manual-setup`,
  `security-review-required`, `approved-and-verified`. Verification method
  `maintainer-reviewed` - the bot's own note: "Verification applies only to
  the exact marketplace snapshot and is not a security audit," so don't
  treat this as a blanket all-clear for every future change, just for what
  actually shipped at `v0.9.9`. Automated validation passed on first try;
  automated security baseline came back `review-required` (expected -
  pkexec, AUR installs, service file), which routed to a human reviewer
  (`HANCORE-linux`). That reviewer found real issues against commit
  `b19504c` first (High/Medium ones directly in `minispace-mode.sh`, fixed
  in `775311d`), then the pinning finding (unpinned AUR/kernel-module
  installs, privileged files installed straight from the mutable checkout)
  went through **nine more fix rounds**, each catching something real on
  re-examination - the history below is kept in full because the lessons
  in it (and in "Established patterns" further down) generalize well
  beyond this one submission, to any script here that does a privileged
  install/replace/multi-instance operation in the future. Don't assume a
  new change in this area is safe just because this history exists -
  re-derive from the actual current code and the actual tool's documented
  behavior, the same way each round below did:
  - **v0.9.0**: pinned `ryzenadj` to the stable AUR package (not `-git`),
    built `ryzen_smu` from one SHA-verified upstream commit via DKMS
    bypassing AUR entirely, added an embedded-SHA256 check to
    `fan/minispace-fan-setup.sh` before its privileged installs, pointed
    README's/`install.sh`'s one-liner at a tagged release instead of `main`.
  - **v0.9.1**: fixed a TOCTOU in `fan-setup.sh` (it checked
    `$HERE/minispace-fand.{py,service}` then separately re-opened the same
    mutable path to copy it - fixed by staging into a root-owned
    `mktemp -d` once, verifying *that* copy, installing only from it after)
    and reordered `install.sh` to build+verify each replacement completely
    before removing anything old (a failed build used to risk leaving
    neither the old nor new package installed).
  - **v0.9.2**: pinned the AUR `ryzenadj` *recipe* itself to one commit SHA
    (the clone was unpinned even after its upstream source was already
    checksummed) and added a real rollback for the `ryzenadj` swap
    specifically (caches the old package's cache-file path, restores from
    it if the new install fails) - confirmed first via `pacman -U --help`
    that no `--ask`/equivalent exists in this pacman version to make the
    conflict-resolving swap a single atomic transaction, so rollback was
    the honest alternative, not a workaround for not trying.
  - **v0.9.3**: the rollback added in v0.9.2 only checked the cache file
    existed *after* a failed install, not before removing the old package
    - fixed to check up front and refuse to remove if there's no cache
    file to fall back to. Also reordered the `ryzen_smu` swap so `dkms
    install` of the new module runs *before* removing the old AUR
    package (previously: remove old, then install new - the exact gap
    just fixed for ryzenadj, still open here). Reasoned (wrongly, as
    v0.9.4 below found) that this reorder was sufficient, based on
    `dkms install` writing to an unversioned shared path - without
    checking the actual DKMS manual for how `install` behaves when a
    *different* version of the same module is already active.
  - **v0.9.4**: the reviewer cited the actual DKMS manual (`dkms.8`,
    `install` section) showing the v0.9.3 reasoning was wrong: "If a
    different version of the module is installed for that kernel, it is
    uninstalled first" - meaning `dkms install ryzen_smu/<new>` itself
    implicitly uninstalls the old AUR package's registered version
    *before* installing the new one, regardless of what order this
    script's own pacman/dkms calls run in. No script-level reordering
    could prevent this - it's internal to `dkms install`. Fixed with a
    real rollback instead: capture whichever version is currently marked
    `installed` for this kernel *before* calling `dkms install` for the
    new one, and if that install fails, `dkms install` the old version
    back. Caught and fixed a real bug of its own while testing this: the
    detection line piped `dkms status | grep ... | grep ... | sed ...`
    into a bare variable assignment under `set -euo pipefail` - when
    there's genuinely no match (the normal case right after this script's
    own `dkms remove --all` of a stale same-version entry), `grep`'s
    exit 1 propagated through the whole pipe and silently aborted the
    script. Needed `|| true` on the assignment.
  - **v0.9.5**: the reviewer caught that the v0.9.4 `|| true` fix was too
    blunt - it discarded `dkms status`'s own stderr and any non-zero
    exit together with the (separately legitimate) "no match" case, so
    a genuinely FAILED status query would silently look identical to a
    confirmed-empty one, and the replacement would proceed with no
    recorded rollback target even though a module might really already
    be installed. Confirmed empirically that `dkms status <anything>`
    exits 0 even for a module that was never registered at all (that's
    the expected "confirmed empty" case) - so a non-zero exit from that
    call specifically means the query itself broke, a genuinely
    different, unknown-state case. Split into two checks: the raw
    `dkms status` call now `die`s immediately if it fails (unknown
    prior state, refuse to proceed), and only the subsequent
    already-validated-output parsing (where "no match" is a legitimate,
    confirmed-empty result) keeps `|| true`. Re-tested the full
    install.sh; clean. Live profile-switch regression hit `pkexec`
    timing out repeatedly during this round specifically - the same
    pre-existing environment flakiness documented below, re-confirmed
    independently (bare `pkexec echo` also timed out, unrelated to any
    script logic) - re-ran it successfully once `pkexec` recovered
    (confirmed in the v0.9.6 round below).
  - **v0.9.6**: the reviewer found that simply RE-RUNNING `install.sh`
    when `ryzen_smu/$RYZEN_SMU_VER` was already the active, working
    module for this kernel would still `rm -rf` its source directory
    and `dkms remove --all` its registration *before* rebuilding an
    identical copy of itself - so a build failure partway through (a
    kernel upgrade without matching headers yet, say) could turn a
    previously-WORKING system into one with no module at all, and the
    v0.9.4/v0.9.5 rollback logic would never even be reached, since it
    only captures state right before `dkms install` - by which point
    this exact registration was already gone. This affects anyone who
    already has the pinned version installed from an earlier run, not
    just a fresh install. Fixed by skipping the whole rebuild (clone,
    verify, `rm -rf`, `dkms remove --all`, add, build, install) whenever
    `dkms status` already shows this exact pinned version as `installed`
    for the running kernel - true idempotency is detecting "already
    done" and doing nothing, not redoing the work (and its risk) on
    every re-run. Also skipped the forced `modprobe -r`+`modprobe`
    reload in that same case, for the same reason - no need to disrupt
    an already-fine, already-loaded module. Confirmed the skip path
    fires correctly on this dev machine (which already has the pinned
    version active from earlier rounds); didn't additionally re-test
    the rebuild branch itself, since its internal code is unchanged
    from v0.9.0-v0.9.5 (already tested multiple times before), only the
    condition under which it now runs. Live profile-switch regression
    confirmed clean once `pkexec` recovered from the v0.9.5 round.
  - **v0.9.7**: the reviewer caught that the "clear any existing dkms
    entry for this version" step the v0.9.6 skip-check still falls
    through to on a rebuild used `dkms remove "ryzen_smu/$RYZEN_SMU_VER"
    --all` - and `--all` removes that module/version combination for
    *every* kernel it's registered against, not just the one being
    rebuilt. On a system with an older or fallback kernel still
    installed and still genuinely working on this pinned version, that
    `--all` would wipe out the OLDER kernel's working registration too,
    purely as a side effect of rebuilding for the newly-booted kernel -
    so a missing header package for the new kernel could then leave
    *neither* kernel with the module on disk, even though the older
    one had done nothing wrong. Confirmed via `dkms --help`/`man dkms`
    that `remove` takes a `-k <kernel>` option to scope the removal to
    one specific kernel, instead of `--all` - used that instead, and
    also scoped the "is there something stale to clear" check itself
    to the current kernel's own line (previously it matched on module
    name and version alone, so it could trigger `--all` based on
    nothing but a *different* kernel's entry existing). The shared
    `/usr/src/ryzen_smu-$RYZEN_SMU_VER` source directory recreated
    earlier in this branch was double-checked and found NOT to be a
    similar risk: DKMS keeps each kernel's actual built/installed `.ko`
    files elsewhere (`/var/lib/dkms/.../  <kernel>/...` and
    `/usr/lib/modules/<kernel>/...`), and the pinned-by-SHA source this
    script writes there is always byte-identical to what was there
    before, so recreating it doesn't affect any kernel's already-built
    output. Verified the fix with a simulated multi-kernel `dkms
    status` output (this dev machine only has one kernel installed, so
    the real scenario can't be reproduced live here) - confirmed the
    old code would have triggered `--all` from only another kernel's
    entry existing, and the fixed code does not. Re-ran the full
    install.sh live on this single-kernel machine; unaffected, still
    takes the v0.9.6 skip-rebuild path correctly.
  - **v0.9.8 (self-audit, not a reviewer finding)**: after 8 straight
    reviewer rounds each catching something real, did a full
    fine-tooth-comb pass over every script in the plugin (not just
    install.sh) looking for the same bug shapes before waiting for a
    9th round. Found two minor things, neither comparable in severity
    to what the reviewer has caught (no supply-chain, TOCTOU, or
    data-loss risk in either): (1) `fan-setup.sh` unconditionally
    `systemctl restart`ed the fan daemon on every `install` run even
    when already correctly running with identical files - same shape
    as the v0.9.6 ryzen_smu forced-reload fix, far lower stakes (a
    ~1s gap in fan readings, not a kernel module), fixed by comparing
    the staged files/config against what's already installed and
    skipping the restart when nothing changed; (2)
    `minispace-brightness.sh` passed `$pct` straight to `brightnessctl
    set "${pct}%"` with no validation - not an injection risk (no
    shell involved, unprivileged), just a missing sanity check, fixed
    with a `^[0-9]+$`/0-100 range check. Also swept every other script
    (`minispace-mode.sh`, `-stats.sh`, `-refresh.sh`, `-fan.sh`) and
    `Panel.qml`'s process calls (all use the safe array-argv `command:
    [...]` form, no shell-string interpolation) and found nothing
    else. Verified the embedded SHA256 hashes in `fan-setup.sh` still
    match the current files (no silent drift). Tested both fixes live:
    the brightness validation correctly accepts 0-100 and rejects
    non-numeric/out-of-range input; the fan-setup restart-skip was
    confirmed via `bash -x` trace to correctly set `restart_needed=0`
    once the installed files/config genuinely match, and printed its
    new skip message on a clean re-run.
  - **v0.9.9**: the reviewer found that the v0.9.7 fix (which correctly
    stopped `dkms remove --all` from wiping a fallback kernel's working
    registration) still unconditionally called `sudo dkms add
    "ryzen_smu/$RYZEN_SMU_VER"` on a rebuild - but `dkms add` registers
    a module/version ONCE, system-wide, not per-kernel. Confirmed this
    directly rather than trusting the reviewer's citation blind:
    running `dkms add` on an already-registered module/version fails
    with exit 3, "Error! DKMS tree already contains: ..." / "You
    cannot add the same module/version combo more than once" - no
    kernel qualifier in that check at all. So on a system with the
    pinned version already registered for a fallback kernel, booting a
    new kernel that doesn't have it yet would hit this `dkms add`
    failure and abort the whole script under `set -e`, stopping setup
    for the running kernel entirely even though nothing was wrong.
    Fixed by checking whether this version is registered ANYWHERE
    (any kernel) before calling `dkms add` - only populate the source
    tree and add it when there's no registration at all; otherwise
    reuse the existing registration and its already-verified source
    tree, and just build/install for the running kernel (exactly what
    the reviewer's suggested fix described). While testing this with a
    throwaway dummy dkms module (to avoid touching the real,
    live-depended-on ryzen_smu registration on this dev machine),
    found and fixed a related gap of my own before it shipped: `dkms
    status` formats a module/version that's been added but never built
    for ANY kernel differently from a per-kernel built line -
    `module/version: added` (no kernel, no comma) vs `module/version,
    kernel, arch: status` - confirmed empirically, not assumed. The
    first version of this fix's "is it registered anywhere" check only
    matched the comma form, so it would have missed an added-but-
    never-built entry and tried to re-add it anyway, hitting the exact
    same failure this fix was meant to prevent. Fixed by matching
    either terminator (`^ryzen_smu/$RYZEN_SMU_VER[,:]`), anchored to
    line-start so a different, longer version sharing this one's
    prefix can't false-positive. Verified all four cases (per-kernel
    built elsewhere, added-only elsewhere, not registered at all, a
    different version sharing the prefix) with simulated `dkms status`
    output before trusting it. Re-ran the full install.sh live; still
    correctly takes the no-op skip path on this already-migrated,
    single-kernel dev machine.
  - **v0.9.10 (self-initiated, not a reviewer finding - found while checking
    why a README screenshot didn't appear on the listing page)**: added a
    screenshot to the README and confirmed it resolves via
    `raw.githubusercontent.com` (200), but it never shows on the actual
    marketplace listing page - checked why rather than assume a caching
    delay. The listing page (`plugin.html`) is client-rendered from
    `catalog.json`, and a plugin's detail-page image comes from an explicit
    `previewImage` field in that catalog entry (validated through
    `safePreviewSrc()` in `assets/js/plugin.js`, which does accept an
    arbitrary `https:` URL, not just the marketplace's own
    `assets/img/plugins/...` path) - it is NOT scraped from the README's
    markdown/images at all. Our catalog entry (fetched directly) had no
    `previewImage` key; 6402/7437 other listed plugins do, all pointing at
    `assets/img/plugins/...` (marketplace-hosted copies, resized by the
    marketplace's own build). **Corrected same day, below (v0.9.11)**: this
    first pass wrongly concluded it wasn't plugin-repo-settable at all -
    checked the marketplace's actual `scripts/build-catalog.mjs` and found
    it is, just not from the README.
    While fetching our own `catalog.json` entry to check the above, noticed
    `"omarchyCompat": {"status": "needs-fixes", "issues":
    ["qt612-unqualified-color"]}` - a real, previously-unnoticed finding,
    not from the human reviewer (the marketplace's own static QML compat
    checker, informational/non-blocking per its own test suite, which is
    why it didn't block approval). Confirmed via `gh search code` across
    public repos that this flag means: Qt 6.12 ships its own built-in
    `Color` type, which can shadow a plugin's own `qs.Commons` `Color`
    singleton when it's used unqualified (`import qs.Commons` without an
    alias) - several other marketplace plugins hit and fixed the identical
    flag the same way. `Panel.qml` imported `qs.Commons` unqualified and
    used bare `Color.foreground`/`Color.urgent` in 4 places. Fixed by
    adding a second, aliased import (`import qs.Commons as Commons`)
    alongside the existing unqualified one - NOT replacing it, since
    `Style.*` (also from `qs.Commons`, used extensively elsewhere in this
    file) isn't part of this compat flag and would have broken if the
    unqualified import were removed instead of supplemented - then
    qualifying just the 4 `Color.` references to `Commons.Color.`. Verified
    with `omarchy plugin validate .` (exit 0) and `omarchy agent look
    plugin .` (screenshotted the live widget, "Balanced" label rendering
    correctly, no QML errors reported).
  - **v0.9.11 (self-initiated - the user pointed out other plugins have
    listing pictures, prompting a second, more careful look instead of
    trusting the v0.9.10 conclusion)**: read the marketplace's actual
    `scripts/build-catalog.mjs` (via `gh search code`/`curl` on its raw
    source, not just its client-side JS) rather than stop at the first
    plausible-looking answer. Found `previewPathFor(source, context)`
    checks, in order: (1) an explicit `source.previewPath` override, (2) an
    explicit `source.previewImage` - a `raw.githubusercontent.com` URL that
    must point into the listed repo itself, (3) **auto-discovery**: any
    root-level (not in a subfolder) file matching
    `/^preview\.(?:png|jpe?g|webp|avif)$/i` in the plugin's own repo tree.
    (1) and (2) are marketplace-side config this plugin doesn't have access
    to; (3) is exactly the one a plugin's own repo controls - and our
    screenshot was at `screenshots/panel.png`, which matches none of these
    (wrong name, wrong location). The marketplace then downloads that file,
    validates it (PNG/JPEG/WebP/AVIF, ≤40M pixels), and generates its own
    resized `-card.webp`/`-detail.webp` copies under `assets/img/plugins/`
    - explaining why every other plugin's `previewImage` pointed at a
    marketplace-hosted path rather than the plugin's own repo: that's the
    marketplace's own processed OUTPUT, not necessarily what the plugin
    submitted as input. Fixed by moving `screenshots/panel.png` to
    `preview.png` at the repo root (and pointing README's image reference
    at the new path) - no version bump, since this changes nothing about
    the plugin's actual installed behavior, same as the v0.9.10-adjacent
    screenshot-add commit. **Confirmed NOT instant, checked the actual
    trigger rather than just wait-and-hope**: read
    `.github/workflows/refresh-catalog.yml` in the marketplace repo - the
    full catalog rebuild (which re-derives `previewImage`, `version`,
    `omarchyCompat`, everything) runs on `cron: "17 4 * * *"` (04:17 UTC
    daily) or manual `workflow_dispatch` only, NOT on every push to a
    listed plugin's repo. Re-checked `catalog.json` at 2026-12-06 03:23 UTC
    (pushed `preview.png` well before that) - still showed the stale
    `v0.9.9`/`67bd97c3b...`/`qt612-unqualified-color` snapshot from the
    original approval, confirming no refresh had run since. Next scheduled
    refresh: 2026-12-06 04:17 UTC. Check `catalog.json` again sometime
    after that (the job itself can take a while - refresh, test, publish,
    deploy are separate sequential jobs) before concluding either way.
  - **The listing page has no quick-install command box for this plugin -
    intentional, not a bug.** The user asked why. Our catalog entry has
    `installAvailable: false` and a generic `installNote` ("requires
    additional setup... follow the upstream installation instructions").
    Traced this to `communityInstall()` in `build-catalog.mjs`: a plugin
    gets the default `installAvailable: true` +
    `omarchy plugin add <repo> --enable` one-liner UNLESS the marketplace's
    own submission config carries a `mode: "manual"` installation override
    for it - which ours does, set in the marketplace repo (not ours),
    almost certainly by the reviewer during approval, matching the issue's
    `manual-setup` label. This is correct: `omarchy plugin add` alone only
    adds the QML widget shell - it doesn't install `ryzenadj`, build
    `ryzen_smu`, load kernel modules, or set up the fan service, so showing
    that as "the install command" would silently ship a broken widget.
    Nothing to fix on our side; don't re-investigate this as a bug later.
  - **Still not re-verified live, carried forward from v0.9.4**: the
    actual failure-and-rollback path itself (forcing `dkms install` of
    the new version to fail while an old registered version is
    genuinely still present) - the old AUR package needed to force that
    exact scenario is no longer installed on this dev machine, and
    reinstalling it just to test this was already blocked once this
    session as resurrecting something being actively retired. If a real
    rollback failure report ever comes in, start by actually
    reproducing that exact scenario rather than trusting this code's
    untested failure branch.
  - One open point from v0.9.1, not fixed and maybe not fully fixable:
    `fan-setup.sh` is still *run* as root straight from the mutable
    checkout, so checksum-verifying the files it installs doesn't protect
    against someone editing `fan-setup.sh` itself before `sudo` runs it -
    the same trust boundary the whole plugin already has (`omarchy plugin
    add` itself warns plugins "run as arbitrary, unsandboxed code"), and
    there's no plugin-signing mechanism in the ecosystem to lean on.
  The issue is now closed out (published, `approved-and-verified`), but
  check it for any new comment before assuming that's still current -
  a published listing can still get a follow-up report.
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

- **When a conclusion about external tooling rests on reading its
  client-side JS/UI only, say so and treat it as provisional - the real
  answer is usually in server-side/build code, not the browser-visible
  layer.** v0.9.10 concluded (from `plugin.js` alone) that the marketplace
  listing's preview image "isn't something a plugin's README can set by
  itself" - wrong, corrected the same day in v0.9.11 by reading
  `scripts/build-catalog.mjs`, the actual ingestion code, which turned out
  to auto-discover a root-level `preview.*` file in the plugin's own repo.
  The user pointed out the discrepancy (other plugins visibly have
  pictures) rather than this being caught independently - a reminder to
  keep checking rather than stop at the first plausible-sounding answer,
  especially one built from only one layer of a multi-layer system.
- **Qualify `qs.Commons` identifiers that collide with a Qt 6.12 built-in
  type, without un-qualifying the rest.** `Color` is the one that collides
  (Qt 6.12 ships its own `Color` type) - the marketplace's static compat
  checker flags bare `Color.*` usage as `qt612-unqualified-color`. Fix by
  ADDING `import qs.Commons as Commons` alongside the existing unqualified
  `import qs.Commons`, then qualifying only the colliding identifier
  (`Color.` -> `Commons.Color.`). Don't replace the unqualified import
  outright - this file also uses `Style.*` from the same module extensively
  and unqualified, which isn't part of the Qt 6.12 collision and would
  break for no reason if the plain import were removed (v0.9.10).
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
  a tagged release path (currently `.../v0.9.10/install.sh`) so what a user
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
  new install fails. The ryzen_smu dkms swap originally got only a clear
  error message here instead of a real rollback (reasoning that "rolling
  back" would mean rebuilding the whole old package) - a later round
  (v0.9.4) added a real one anyway: capture whichever dkms version is
  currently `installed` for this kernel before the new `dkms install`
  call, and `dkms install` that captured version back if the new one
  fails. Don't assume a rollback is impractical without checking whether
  the "old" state is still cheaply reachable (it was - via dkms itself,
  not a full package rebuild).
- **Verify a rollback's prerequisite exists BEFORE the point of no
  return, not after.** The first version of the ryzenadj rollback above
  computed the old package's expected cache-file path, removed the old
  package, and only then checked whether that cache file actually
  existed - discovering a missing safety net only once it was too late to
  matter. Fixed to check first and refuse to remove anything if the
  fallback isn't actually there. When adding any "if X fails, fall back
  to Y" path, confirm Y is available before taking the step that would
  make Y necessary, not inside the failure branch.
- **Prefer installing the replacement before removing the original,
  for every swap, not just the first one you think of.** Applied this to
  the ryzenadj package swap in v0.9.1 but missed that the ryzen_smu dkms
  swap had the identical shape (remove old AUR package, then dkms
  install new) until a later review round pointed it out. When one swap
  in a script gets a build-before-remove or install-before-remove fix,
  check every other swap in the same script for the same shape.
- **A tool's own behavior can undo a script-level reordering fix -
  check the tool's actual manual for implicit side effects before
  trusting indirect evidence (like a file path, or what a log happened
  to show) as proof an ordering fix is sufficient.** v0.9.3 reordered
  `install.sh` to `dkms install` the new `ryzen_smu` version before
  removing the old AUR package, reasoning from an unversioned-looking
  destination path in this script's own logs that this made the two
  independent. It didn't: `dkms install`'s own documented behavior
  (`dkms.8`, INSTALL section) is to uninstall whatever *different*
  version of the same module is currently active for that kernel FIRST,
  regardless of what order the surrounding script calls things in - the
  reviewer caught this by citing the actual manual, not more testing.
  When a reviewer (or anyone) cites a tool's own docs against a claim,
  read that doc section before defending or re-reasoning the claim.
- **A bare `var="$(pipe | with | several | commands)"` assignment is NOT
  exempt from `set -e` the way an `if`/`&&`/`||` condition is - pipefail
  will abort the script on a "no match" grep inside it.** Hit this
  live in v0.9.4: `old_ryzen_smu_ver="$(dkms status ... | grep ... |
  grep ... | sed ... | head -1)"` silently aborted the whole script
  (no error message at all) the first time there was genuinely no
  match, because an early `grep`'s exit 1 propagated through the pipe
  under `pipefail` into a plain assignment statement. Add `|| true` (or
  restructure into an `if`) whenever "no match" is a valid, expected
  outcome of a pipe assigned this way - don't assume assignments are
  implicitly safe the way a condition's pipe would be.
- **A blanket `|| true` can hide a REAL failure, not just the benign
  "no match" case it was added for - check whether the command it's
  attached to can fail for more than one reason before reaching for it.**
  The v0.9.4 fix above used `2>/dev/null ... || true` on the whole
  `dkms status | grep | grep | sed` pipe, which correctly tolerated "no
  match" but ALSO silently swallowed a genuine failure of `dkms status`
  itself - the reviewer caught that this meant a real query failure and
  a confirmed-empty result were indistinguishable, so replacement could
  proceed with no recorded rollback target even when a module actually
  was installed. Fixed in v0.9.5 by splitting the command that can
  genuinely fail (the raw `dkms status` call - `die` on non-zero) from
  the parsing of its now-trusted output (where "no match" really is
  just one valid outcome, and `|| true` is correctly scoped there).
  Verified `dkms status <anything>` exits 0 even for an unregistered
  module before relying on that distinction - didn't assume it.
- **"Idempotent" means detecting already-done and doing nothing, not
  silently redoing the same work (and its risk) on every re-run - check
  this for a RE-RUN on a system that already has the end state, not
  just a fresh install.** `install.sh`'s header has claimed "safe to
  re-run - every step is idempotent" since early rounds, but the
  ryzen_smu rebuild step (v0.9.0-v0.9.5) always deleted the existing
  source dir and dkms registration and rebuilt from scratch even when
  the exact pinned version was already installed and working - true on
  a fresh install, but a reviewer (v0.9.6) pointed out that re-running
  on a system already migrated to the pinned version would destroy a
  working module before an unrelated build failure (e.g. a kernel
  upgrade without matching headers yet) could leave it with nothing,
  and none of the rollback logic added in earlier rounds would even be
  reached, since it only captures state right before the final install
  step - by which point the destructive removal had already happened.
  Fixed by checking `dkms status` for the exact pinned version against
  the running kernel FIRST and skipping the entire rebuild (and the
  forced module reload after it) when it's already the active one.
  When testing a "safe to re-run" claim, test it on a system that
  already has the target state, not only on a system that doesn't.
- **A tool's "remove everything matching this" flag (`--all`, `-A`, bare
  wildcard) is scoped to whatever the tool considers "all instances" -
  check what that actually spans before using it to clean up "the one
  I mean".** The v0.9.6 skip-rebuild check called `dkms remove
  "ryzen_smu/$RYZEN_SMU_VER" --all` to clear a stale same-kernel entry
  before rebuilding - but `--all` in dkms means *every kernel this
  module/version is registered against*, not just the current one. On
  a system with an older/fallback kernel still installed and still
  genuinely working on this version, that single call would silently
  remove ITS working registration too - a reviewer (v0.9.7) caught
  this before it shipped against a real multi-kernel system. Checked
  `dkms --help`/`man dkms` and found `remove` takes `-k <kernel>` to
  scope to one kernel specifically - used that instead of `--all`, and
  fixed the "is there something to clear" check itself to filter on
  the current kernel's own line too (it had been matching on module
  name and version alone, so a *different* kernel's entry existing was
  enough to trigger the broad removal). Verified the distinction with
  a simulated multi-kernel `dkms status` string, since this dev
  machine only has one kernel installed and the real scenario can't be
  reproduced live here.
- **A tool's own registration/scoping model may differ between
  operations that look parallel (`add` vs `build`/`install`) - check
  each one's actual scope separately, don't assume they all share the
  same granularity.** `dkms build`/`install` are per-kernel; `dkms
  add` is NOT - it registers a module/version once, system-wide.
  v0.9.7 fixed the per-kernel `remove` scoping but left `dkms add`
  unconditional, so it still failed outright (exit 3, "DKMS tree
  already contains...") whenever the pinned version was already
  registered for a different kernel - a reviewer (v0.9.9) caught this.
  Confirmed the exact failure directly (`sudo dkms add` on an
  already-registered module/version on this real machine, non
  -destructive to test) rather than trusting the citation blind.
  Fixed by checking whether the version is registered anywhere before
  calling `add`, reusing the existing registration otherwise. While
  testing THIS fix, found `dkms status` formats an "added but never
  built for any kernel" entry differently from a per-kernel built one
  (`module/version: added`, no comma, vs `module/version, kernel,
  arch: status`) - confirmed with a throwaway dummy dkms module
  (`dkms add dummy/1.0` then `dkms status dummy`) rather than assumed,
  specifically to avoid testing against the real, live-depended-on
  ryzen_smu registration on this dev machine. The first version of
  the new check only matched the comma form and would have missed
  this case. When verifying one dkms operation's output format,
  checking it against a throwaway module of the same kind is safer
  than experimenting against a module this machine actually depends
  on - and check EVERY status line format dkms can produce for that
  query, not just the one already seen in this session's prior tests.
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
