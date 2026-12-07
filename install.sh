#!/usr/bin/env bash
# One-command installer for MiniSpace. Download, read it, then run it - not
# piped straight into bash, and not from the mutable `main` branch, so what
# you read is what actually runs:
#
#   curl -fsSL https://raw.githubusercontent.com/heartlandtechforge/omarchy-minispace/v0.9.10/install.sh -o /tmp/minispace-install.sh
#   less /tmp/minispace-install.sh
#   bash /tmp/minispace-install.sh
#
# Use the latest release tag, not necessarily v0.9.10 - check
# https://github.com/heartlandtechforge/omarchy-minispace/tags
#
# Installs every dependency (official repo + AUR), loads the kernel modules
# ryzenadj needs, registers them to load at boot (those two steps on AMD
# only), then adds the plugin via
# `omarchy plugin add`. Safe to re-run - every step is idempotent.
set -euo pipefail

REPO_URL="https://github.com/heartlandtechforge/omarchy-minispace"

say() { printf '\n==> %s\n' "$1"; }
die() { printf 'error: %s\n' "$1" >&2; exit 1; }

command -v omarchy >/dev/null 2>&1 || die "omarchy CLI not found - this plugin is Omarchy-only."
command -v pacman >/dev/null 2>&1 || die "pacman not found - this installer is Arch/Omarchy-only."

say "Installing official-repo dependencies (jq, brightnessctl)"
sudo pacman -S --needed --noconfirm jq brightnessctl

# Everything between here and "Adding the plugin" is AMD-only (ryzenadj and
# the ryzen_smu kernel module). Intel uses the kernel's own RAPL interface,
# so it needs nothing built or loaded.
cpu_vendor="$(awk -F': ' '/^vendor_id/ { print $2; exit }' /proc/cpuinfo)"
case "$cpu_vendor" in
  AuthenticAMD) ;;
  GenuineIntel)
    say "Intel CPU detected - skipping the AMD tools. Adding the plugin"
    omarchy plugin add "$REPO_URL" --enable --yes
    printf '\nDone. Switching power profiles asks for your password.\n'
    exit 0
    ;;
  *) die "unrecognized CPU vendor '$cpu_vendor' - this plugin supports AMD and Intel only." ;;
esac

AUR_HELPER=""
for h in yay paru; do
  command -v "$h" >/dev/null 2>&1 && { AUR_HELPER="$h"; break; }
done
[ -n "$AUR_HELPER" ] || die "no AUR helper found (yay or paru). Install one first: https://github.com/Jguer/yay#installation"

say "Building ryzenadj (AUR, pinned recipe revision) before touching any existing install"
# Built via a direct AUR clone + makepkg, not through $AUR_HELPER's
# own install flow, and deliberately BEFORE anything existing is
# removed: a marketplace reviewer found the previous order (remove the
# old package, then build+install the new one) could leave a failed
# build with NEITHER package installed - a real regression from a
# working setup (omacom/omarchy-plugin-marketplace#16994). Building
# first means a failure here never touches the existing ryzenadj-git.
#
# The AUR repo itself is a moving target (any AUR maintainer can push a
# new PKGBUILD at any time) - a second reviewer pass pointed out that
# cloning it unpinned meant the *recipe*, not just ryzenadj's own
# upstream source, was still unpinned. Checked out at one specific full
# commit SHA instead, same pin-by-SHA pattern as ryzen_smu below
# (confirmed this commit's PKGBUILD builds pkgver=0.19.0 pkgrel=1, the
# version this script has always targeted).
RYZENADJ_AUR_COMMIT="3534651beaca51f5a9ebb5502167e9d003d3dcb0"
ryzenadj_work="$(mktemp -d)"
trap 'rm -rf "$ryzenadj_work"' EXIT
git clone --quiet https://aur.archlinux.org/ryzenadj.git "$ryzenadj_work/ryzenadj"
git -C "$ryzenadj_work/ryzenadj" checkout --quiet "$RYZENADJ_AUR_COMMIT"
ryzenadj_actual_commit="$(git -C "$ryzenadj_work/ryzenadj" rev-parse HEAD)"
[ "$ryzenadj_actual_commit" = "$RYZENADJ_AUR_COMMIT" ] \
  || die "ryzenadj AUR checkout landed on $ryzenadj_actual_commit, not the pinned $RYZENADJ_AUR_COMMIT - refusing to build it"
(cd "$ryzenadj_work/ryzenadj" && makepkg -s --noconfirm)
ryzenadj_pkg="$(find "$ryzenadj_work/ryzenadj" -maxdepth 1 -name 'ryzenadj-[0-9]*.pkg.tar.zst' | head -1)"
[ -n "$ryzenadj_pkg" ] || die "ryzenadj build produced no package - aborting before touching the existing install"

say "Installing the newly built ryzenadj"
# ryzenadj-git conflicts with the stable package (same binary, different
# versioning scheme). pacman has no --noconfirm-safe way to resolve a
# package-name conflict and install the replacement in one transaction
# (its automatic conflict-removal prompt defaults to refuse under
# --noconfirm, and there's no --ask equivalent in this pacman version) -
# so the old package is explicitly removed first, which is the gap a
# reviewer flagged: a failure installing the new .pkg.tar.zst right
# after would leave neither installed. Mitigated with a real rollback:
# if the new install fails, restore the old package from pacman's cache.
#
# A second reviewer pass caught that the rollback archive's existence
# was only checked AFTER a failed install, not before removing the old
# package - meaning a missing cache file was only discovered once it
# was already too late to matter. Now checked up front: if there's an
# old package installed but no cached copy of it to fall back to, this
# refuses to remove it rather than proceed without a safety net.
# `pacman -Qi` resolves through virtual "provides" (the stable ryzenadj
# package itself provides "ryzenadj-git", so once it's installed -Qi on
# the old name finds the NEW package and reports success) - use `-Qq`
# and an exact-line match instead, or a stale "-git" install looks
# already gone on a re-run when it never was, or (as happened once while
# testing this) a plain remove targets a name that was never literally
# installed and fails with "target not found".
old_ryzenadj_cache=""
if pacman -Qq | grep -qx ryzenadj-git; then
  old_ryzenadj_cache="$(pacman -Qi ryzenadj-git | awk -F': ' '
    /^Name/{n=$2} /^Version/{v=$2} /^Architecture/{a=$2}
    END{print "/var/cache/pacman/pkg/" n "-" v "-" a ".pkg.tar.zst"}')"
  [ -f "$old_ryzenadj_cache" ] \
    || die "ryzenadj-git is installed but no cached package ($old_ryzenadj_cache) exists to roll back to if the new install fails - refusing to remove it. This usually means pacman's cache has been cleared (e.g. paccache -r); if you're fine proceeding without a rollback, remove ryzenadj-git yourself first (sudo pacman -R ryzenadj-git) and re-run this script."
  sudo pacman -R --noconfirm ryzenadj-git
fi
if ! sudo pacman -U --noconfirm "$ryzenadj_pkg"; then
  if [ -n "$old_ryzenadj_cache" ]; then
    echo "warning: installing the new ryzenadj failed - restoring ryzenadj-git from cache" >&2
    sudo pacman -U --noconfirm "$old_ryzenadj_cache" \
      || echo "error: restoring ryzenadj-git from cache also failed - reinstall manually: $AUR_HELPER -S ryzenadj-git" >&2
  fi
  die "failed to install the new ryzenadj package"
fi

say "Building ryzen_smu from a pinned upstream commit, before touching any existing install"
# amkillam/ryzen_smu at one specific, full-length commit SHA - confirmed
# compatible with ryzenadj's own version check on real V3 hardware (see
# README "Why ryzen_smu is a real dependency"). Pinning by full SHA is
# itself the integrity check: git's content-addressing means this exact
# string can only ever resolve to this exact source tree, unlike a
# branch name or a short hash.
RYZEN_SMU_REPO="https://github.com/amkillam/ryzen_smu.git"
RYZEN_SMU_COMMIT="d2983668300dd2a598e5a7dc40e71ce0678cc270"
RYZEN_SMU_VER="d298366"

# `dkms status` exits 0 even for a module that's never been registered
# at all (confirmed empirically: empty output, exit 0) - a non-zero
# exit here specifically means the query itself failed, a genuinely
# different, unknown-state case from a confirmed-empty one. A reviewer
# caught an earlier version of this check discarding stderr and any
# non-zero exit together with "no match", so refuse to proceed with any
# of the replacement logic below on an unknown state rather than assume
# it's safe.
dkms_smu_status="$(dkms status ryzen_smu 2>&1)" \
  || die "dkms status query for ryzen_smu failed - refusing to proceed with an unknown prior-install state (not a confirmed-empty one). Output: $dkms_smu_status"

# A reviewer found that simply RE-RUNNING this script when
# ryzen_smu/$RYZEN_SMU_VER was already the active, working module for
# this kernel would still delete its source directory and its dkms
# registration below before rebuilding an identical copy of itself - so
# a build failure partway through (e.g. a kernel upgrade without
# matching headers yet) could turn a previously-WORKING system into one
# with no ryzen_smu module at all, and the rollback logic further below
# would never even be reached, since it only captures state right
# before `dkms install` - by which point this exact same-version
# registration is already gone (omacom/omarchy-plugin-marketplace#16994).
# Skip the whole rebuild when this exact pinned version is already
# installed and active: there's nothing to gain from replacing it with
# an identical copy, and real idempotency means detecting "already
# done" and doing nothing, not redoing the work - and the risk - every
# single re-run.
ryzen_smu_rebuilt=0
if printf '%s\n' "$dkms_smu_status" \
    | grep -F "ryzen_smu/$RYZEN_SMU_VER, $(uname -r)," | grep -q ": installed"; then
  say "ryzen_smu/$RYZEN_SMU_VER is already installed and active for this kernel - skipping rebuild"
else
  ryzen_smu_rebuilt=1
  src_dir="/usr/src/ryzen_smu-$RYZEN_SMU_VER"

  # dkms registers a module/version combination ONCE, system-wide - not
  # per-kernel the way `dkms build`/`install` are. Confirmed directly:
  # `sudo dkms add` on an already-registered module/version fails with
  # exit 3, "Error! DKMS tree already contains: ..." / "You cannot add
  # the same module/version combo more than once" - no kernel qualifier
  # in that check at all. A reviewer caught that unconditionally calling
  # `dkms add` here aborted this whole script (under `set -e`) whenever
  # this exact pinned version was ALREADY registered for a different
  # (e.g. fallback) kernel, stopping setup for the running kernel
  # entirely even though nothing was actually wrong. Only (re)populate
  # the source tree and `dkms add` when this version has NO
  # registration anywhere yet; otherwise reuse the existing
  # registration and its already-verified source tree (it was
  # populated by this exact same pinned-SHA checkout step when it WAS
  # added, since that's the only way this script ever populates it),
  # and just build/install for this kernel.
  # `dkms status` formats an "added but never built for any kernel"
  # entry differently from a per-kernel built one - "module/version:
  # added" (no kernel, no comma) vs "module/version, kernel, arch:
  # status" - confirmed directly with a throwaway test module, not
  # assumed. Matched with a regex anchored to line-start, accepting
  # either a comma or a colon right after the pinned version, so both
  # forms are caught (and no longer/different version string sharing
  # this one's prefix can falsely match either).
  if printf '%s\n' "$dkms_smu_status" | grep -qE "^ryzen_smu/$RYZEN_SMU_VER[,:]"; then
    say "ryzen_smu/$RYZEN_SMU_VER is already registered (for a different kernel) - reusing it, building only for this kernel"
  else
    # dkms.conf below is NOT the one the upstream repo ships (its MAKE=
    # line uses a TARGET=/path-autodetection form that isn't what's
    # actually confirmed working here) - it matches the dkms.conf a
    # since-replaced AUR package used, which this exact machine already
    # has running.
    #
    # Same build-before-remove ordering as ryzenadj above: this whole
    # block (clone, checkout, verify, dkms add) runs and can fail -
    # without ever touching whatever ryzen_smu AUR package may already
    # be installed and working. Only once `dkms build` below succeeds
    # does the next section remove it.
    work_dir="$(mktemp -d)"
    trap 'rm -rf "$work_dir" "$ryzenadj_work"' EXIT
    git clone --quiet "$RYZEN_SMU_REPO" "$work_dir/ryzen_smu"
    git -C "$work_dir/ryzen_smu" checkout --quiet "$RYZEN_SMU_COMMIT"
    actual_commit="$(git -C "$work_dir/ryzen_smu" rev-parse HEAD)"
    [ "$actual_commit" = "$RYZEN_SMU_COMMIT" ] \
      || die "ryzen_smu checkout landed on $actual_commit, not the pinned $RYZEN_SMU_COMMIT - refusing to build it"

    sudo rm -rf "$src_dir"
    sudo install -d -m 0755 "$src_dir"
    sudo cp "$work_dir/ryzen_smu"/LICENSE "$work_dir/ryzen_smu"/Makefile \
      "$work_dir/ryzen_smu"/drv.c "$work_dir/ryzen_smu"/smu.c "$work_dir/ryzen_smu"/smu.h \
      "$src_dir/"
    cat <<DKMSCONF | sudo tee "$src_dir/dkms.conf" >/dev/null
PACKAGE_NAME="ryzen_smu"
PACKAGE_VERSION="$RYZEN_SMU_VER"
MAKE[0]="make -C \$kernel_source_dir M=\$dkms_tree/\$PACKAGE_NAME/\$PACKAGE_VERSION/build modules"
BUILT_MODULE_NAME[0]="ryzen_smu"
DEST_MODULE_LOCATION[0]="/kernel/drivers/ryzen_smu"
AUTOINSTALL="yes"
DKMSCONF

    sudo dkms add "ryzen_smu/$RYZEN_SMU_VER"
  fi

  # Safe to clear any EXISTING dkms entry for this exact version AND
  # THIS KERNEL now - the check at the top of this branch already
  # confirmed this exact version isn't the currently active one for
  # this kernel (if it were, we wouldn't be in this branch at all), so
  # at worst this is a stale/partial build of THIS kernel's entry left
  # over from an earlier interrupted run. Scoped to `-k "$(uname -r)"`
  # specifically, NOT `--all` - a reviewer caught that `--all` removes
  # every kernel's instance of this module/version, not just this one.
  # On a system with an older/fallback kernel still installed and still
  # genuinely working on that version, `--all` would wipe out that
  # working registration too, before this kernel's own rebuild even
  # succeeds - so a missing header package for a freshly booted new
  # kernel could leave NEITHER kernel with the module on disk, when
  # the older one had done nothing wrong at all.
  if printf '%s\n' "$dkms_smu_status" \
      | grep -qF "ryzen_smu/$RYZEN_SMU_VER, $(uname -r),"; then
    sudo dkms remove "ryzen_smu/$RYZEN_SMU_VER" -k "$(uname -r)" 2>/dev/null || true
  fi
  sudo dkms build "ryzen_smu/$RYZEN_SMU_VER" \
    || die "dkms build failed - likely missing kernel headers. Try: sudo pacman -S linux-headers (or the headers package matching your kernel), then re-run this script."

  say "Installing the newly built ryzen_smu module"
  # `dkms install` for a module name implicitly uninstalls whatever
  # OTHER version of that same module is currently active for this
  # kernel FIRST - straight from the dkms manual: "If a different
  # version of the module is installed for that kernel, it is
  # uninstalled first, so that none of its kernel modules are left
  # behind." A reviewer caught that installing the new version before
  # removing the old AUR *package* (the previous fix) doesn't actually
  # prevent this - dkms does its own internal uninstall-then-install
  # regardless of what order this script calls things in, so a failure
  # partway through the new install can still leave the kernel with no
  # ryzen_smu module at all. Capture whatever version is currently
  # active for this kernel first, so a failed install has something to
  # roll back to.
  old_ryzen_smu_ver="$(printf '%s\n' "$dkms_smu_status" \
    | grep ", $(uname -r)," | grep ": installed" \
    | sed -E 's#^ryzen_smu/([^,]+),.*#\1#' | head -1)" || true
  if ! sudo dkms install "ryzen_smu/$RYZEN_SMU_VER"; then
    echo "warning: dkms install failed - dkms may have already uninstalled the previous version as part of this attempt; trying to restore it" >&2
    if [ -n "$old_ryzen_smu_ver" ] && [ "$old_ryzen_smu_ver" != "$RYZEN_SMU_VER" ]; then
      sudo dkms install "ryzen_smu/$old_ryzen_smu_ver" \
        && echo "restored ryzen_smu/$old_ryzen_smu_ver" >&2 \
        || echo "error: restoring ryzen_smu/$old_ryzen_smu_ver also failed - the system may have no ryzen_smu module installed. Check 'dkms status' and 'journalctl -xe'." >&2
    else
      echo "error: no previous ryzen_smu version was recorded to restore - the system may have no ryzen_smu module installed." >&2
    fi
    die "failed to install the new ryzen_smu module"
  fi
fi

say "Removing any previous ryzen_smu AUR package"
# There's no stable, versioned ryzen_smu AUR package, only "-git"
# variants that always track upstream HEAD at build time - exactly the
# same unpinned-kernel-module finding. Removed only now that the pinned
# replacement above is already built and installed - which also retires
# the "two incompatible forks" trap this script used to have to explain
# (see README git history if curious). Pure cleanup from here: the new
# module is already in place regardless of what happens to the old
# package's own (now-redundant) DKMS registration.
for pkg in ryzen_smu-dkms-git ryzen_smu_vermeer_phoenix-git; do
  pacman -Qq | grep -qx "$pkg" || continue
  say "Removing $pkg"
  sudo pacman -R --noconfirm "$pkg" "${pkg}-debug" 2>/dev/null \
    || sudo pacman -R --noconfirm "$pkg"
done

say "Loading kernel modules (msr, ryzen_smu) and registering them at boot"
sudo modprobe msr
if [ "$ryzen_smu_rebuilt" -eq 1 ]; then
  # Force a fresh load rather than trust modprobe to no-op correctly: if
  # an older build of ryzen_smu was already loaded in memory (e.g.
  # re-running this script after replacing the AUR package above), a
  # plain `modprobe` on an already-loaded module is a no-op and would
  # silently leave the old one running instead of the one just built.
  # Skipped entirely when nothing was rebuilt above - forcing an
  # unload+reload of a module that's already fine gains nothing and
  # only adds a brief gap where it's not loaded at all.
  sudo modprobe -r ryzen_smu 2>/dev/null || true
fi
sudo modprobe ryzen_smu
printf 'msr\n' | sudo tee /etc/modules-load.d/minispace-msr.conf >/dev/null
printf 'ryzen_smu\n' | sudo tee /etc/modules-load.d/minispace-ryzen_smu.conf >/dev/null

# A fresh module load's sysfs attributes have occasionally not been fully
# readable the instant modprobe returns - this predates the pinning work
# (the original script already carried the rmmod/modprobe retry hint
# below) and was measured, while testing this script, to sometimes take
# longer than a couple of seconds to settle. Retry for up to ~12s rather
# than report a false warning for a timing hiccup.
compat_ok=0
for attempt in 1 2 3 4 5 6; do
  if sudo ryzenadj -i 2>&1 | grep -q "detected compatible ryzen_smu kernel module"; then
    compat_ok=1
    break
  fi
  sleep 2
done
if [ "$compat_ok" -eq 1 ]; then
  echo "ryzenadj <-> ryzen_smu: OK"
else
  echo "warning: ryzenadj did not report the ryzen_smu module as compatible." >&2
  echo "  TDP switching will still work, but the panel/benchmarks can't verify limits." >&2
  echo "  Try: sudo rmmod ryzen_smu; sudo modprobe ryzen_smu" >&2
fi

say "Adding the plugin"
omarchy plugin add "$REPO_URL" --enable --yes

cat <<'EOF'

Done. Two things are deliberately manual (they need your own confirmation):

  1. Passwordless profile switching - minispace-mode.sh calls `pkexec`, so the
     first switch (or every switch, depending on your polkit agent's caching)
     prompts you. To remove that prompt:
       sudo setcap cap_sys_rawio+ep "$(command -v ryzenadj)"

  2. V3 fan RPM + fan-mode buttons (optional, V3 only):
       cd ~/.config/omarchy/plugins/*.minispace/fan && sudo ./minispace-fan-setup.sh install
EOF
