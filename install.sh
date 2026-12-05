#!/usr/bin/env bash
# One-command installer for MiniSpace. Run from a terminal (not piped through
# anything that can't show you its sudo/AUR prompts):
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/heartlandtechforge/omarchy-minispace/main/install.sh)
#
# Installs every dependency (official repo + AUR), loads the kernel modules
# ryzenadj needs, registers them to load at boot, then adds the plugin via
# `omarchy plugin add`. Safe to re-run - every step is idempotent.
set -euo pipefail

REPO_URL="https://github.com/heartlandtechforge/omarchy-minispace"

say() { printf '\n==> %s\n' "$1"; }
die() { printf 'error: %s\n' "$1" >&2; exit 1; }

command -v omarchy >/dev/null 2>&1 || die "omarchy CLI not found - this plugin is Omarchy-only."
command -v pacman >/dev/null 2>&1 || die "pacman not found - this installer is Arch/Omarchy-only."

say "Installing official-repo dependencies (jq, brightnessctl)"
sudo pacman -S --needed --noconfirm jq brightnessctl

AUR_HELPER=""
for h in yay paru; do
  command -v "$h" >/dev/null 2>&1 && { AUR_HELPER="$h"; break; }
done
[ -n "$AUR_HELPER" ] || die "no AUR helper found (yay or paru). Install one first: https://github.com/Jguer/yay#installation"

say "Installing ryzenadj and ryzen_smu (AUR, via $AUR_HELPER)"
# ryzen_smu-dkms-git specifically: it's the fork ryzenadj's own compatibility
# check expects (drv_version format). The maintained-but-differently-versioned
# ryzen_smu_vermeer_phoenix-git fork builds fine but ryzenadj silently
# rejects it and falls back to /dev/mem, which modern kernels
# (CONFIG_STRICT_DEVMEM=y / CONFIG_IO_STRICT_DEVMEM=y, true on Omarchy) block
# outright - without this exact package, ryzenadj can set TDP limits but
# never verify them, and the panel can't show real wattage at all.
"$AUR_HELPER" -S --needed --noconfirm ryzenadj-git ryzen_smu-dkms-git

say "Loading kernel modules (msr, ryzen_smu) and registering them at boot"
sudo modprobe msr
sudo modprobe ryzen_smu
printf 'msr\n' | sudo tee /etc/modules-load.d/minispace-msr.conf >/dev/null
printf 'ryzen_smu\n' | sudo tee /etc/modules-load.d/minispace-ryzen_smu.conf >/dev/null

if sudo ryzenadj -i 2>&1 | grep -q "detected compatible ryzen_smu kernel module"; then
  echo "ryzenadj <-> ryzen_smu: OK"
else
  echo "warning: ryzenadj did not report the ryzen_smu module as compatible." >&2
  echo "  TDP switching will still work, but the panel/benchmarks can't verify limits." >&2
  echo "  Try: sudo rmmod ryzen_smu; sudo modprobe ryzen_smu" >&2
fi

say "Adding the plugin"
omarchy plugin add "$REPO_URL" --enable

cat <<'EOF'

Done. Two things are deliberately manual (they need your own confirmation):

  1. Passwordless profile switching - minispace-mode.sh calls `pkexec`, so the
     first switch (or every switch, depending on your polkit agent's caching)
     prompts you. To remove that prompt:
       sudo setcap cap_sys_rawio+ep "$(command -v ryzenadj)"

  2. V3 fan RPM + fan-mode buttons (optional, V3 only):
       cd ~/.config/omarchy/plugins/*.minispace/fan && sudo ./minispace-fan-setup.sh install
EOF
