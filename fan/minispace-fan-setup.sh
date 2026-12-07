#!/usr/bin/env bash
# Installs or removes the MiniSpace fan RPM service. Run with sudo:
#   sudo ./minispace-fan-setup.sh install
#   sudo ./minispace-fan-setup.sh uninstall
#
# The daemon is copied to a root-owned location rather than run from the
# plugin folder: a root service must never execute a file the user (or a
# plugin update) can rewrite.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB=/usr/local/lib/minispace
UNIT=/etc/systemd/system/minispace-fand.service

# Pinned SHA256 of the exact two files this script installs as root,
# refreshed each time they change (see the repo's release notes for the
# commit they were last computed against). A marketplace security
# reviewer flagged installing privileged files straight from whatever's
# in the checkout at the moment with no check that it's what was
# actually reviewed (omacom/omarchy-plugin-marketplace#16994) - a
# routine `git pull` landing mid-update, a local edit, or a partially
# written checkout could all put different bytes on disk than what this
# script was written to install. Verified fresh, before any privileged
# action, rather than trusted.
EXPECTED_FAND_SHA256="5d5f0a45b732a2f699c0edbf18e63110976f7b674c8e3f86569fca9c30fb38f4"
EXPECTED_SERVICE_SHA256="dbb40a0c013fdd497f13e547f6b367d19280c201319db0ca558cfbf71f874dc5"

verify_sha256() {  # verify_sha256 <file> <expected-hash>
  local file="$1" expected="$2" actual
  actual="$(sha256sum "$file" | awk '{print $1}')"
  if [ "$actual" != "$expected" ]; then
    echo "error: $file does not match its pinned checksum - refusing to install it as root." >&2
    echo "  expected: $expected" >&2
    echo "  actual:   $actual" >&2
    echo "  This usually means the plugin changed since this script's checksums were last" >&2
    echo "  refreshed - update the plugin (omarchy plugin update) and try again." >&2
    exit 1
  fi
}

[ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 1; }

case "${1:-}" in
  install)
    # Same exact match as SUPPORTED in minispace-fand.py. The daemon refuses
    # other boards too, but by then the service and ec_sys would already be
    # installed on them.
    if [ "$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)" != "Micro Computer (HK) Tech Limited" ] \
        || [ "$(cat /sys/class/dmi/id/product_name 2>/dev/null)" != "V3" ]; then
      echo "error: fan control supports only the Minisforum V3 - nothing was installed" >&2
      exit 1
    fi
    owner="${SUDO_USER:-}"
    [ -n "$owner" ] && [ "$owner" != "root" ] || { echo "run via sudo from your own account" >&2; exit 1; }
    # Stage both files into a root-owned temp directory ONCE, verify those
    # staged copies, then install from the staged copies rather than
    # re-reading $HERE a second time - a marketplace reviewer pointed out
    # that checking $HERE and then separately copying from $HERE again
    # leaves a window where the checked-out files could change in between
    # (omacom/omarchy-plugin-marketplace#16994). Once copied here, this
    # root-owned 0700 directory can't be touched by whatever wrote $HERE.
    stage="$(mktemp -d)"
    trap 'rm -rf "$stage"' EXIT
    chmod 0700 "$stage"
    cp "$HERE/minispace-fand.py" "$stage/minispace-fand.py"
    cp "$HERE/minispace-fand.service" "$stage/minispace-fand.service"
    verify_sha256 "$stage/minispace-fand.py" "$EXPECTED_FAND_SHA256"
    verify_sha256 "$stage/minispace-fand.service" "$EXPECTED_SERVICE_SHA256"

    new_fand_conf="uid=$(id -u "$owner")"
    # Only force a restart if something that actually affects the running
    # daemon changed, or it isn't running at all - restarting a correctly
    # running daemon on every re-run (the previous behavior) was needless
    # disruption. Same shape as the ryzen_smu forced-reload fix elsewhere
    # in this plugin, much lower stakes here (a ~1s gap in fan readings,
    # not a kernel module), but no reason not to apply it.
    restart_needed=1
    if systemctl is-active --quiet minispace-fand.service \
        && [ -f "$LIB/minispace-fand.py" ] && [ -f "$UNIT" ] \
        && cmp -s "$stage/minispace-fand.py" "$LIB/minispace-fand.py" \
        && cmp -s "$stage/minispace-fand.service" "$UNIT" \
        && [ "$(cat /etc/minispace/fand.conf 2>/dev/null)" = "$new_fand_conf" ]; then
      restart_needed=0
    fi

    install -d -m 0755 -o root -g root /etc/minispace
    printf '%s\n' "$new_fand_conf" > /etc/minispace/fand.conf
    chmod 0644 /etc/minispace/fand.conf
    install -d -m 0755 -o root -g root "$LIB"
    install -m 0644 -o root -g root "$stage/minispace-fand.py" "$LIB/minispace-fand.py"
    install -m 0644 -o root -g root "$stage/minispace-fand.service" "$UNIT"
    # ec_sys exposes the standard EC read-only for battery temperature; load
    # it now and at every boot, never with write support.
    printf 'options ec_sys write_support=0\n' > /etc/modprobe.d/minispace-ec_sys.conf
    printf 'ec_sys\n' > /etc/modules-load.d/minispace-ec_sys.conf
    modprobe ec_sys write_support=0 || echo "warning: could not load ec_sys; battery temperature unavailable" >&2
    if [ "$(cat /sys/module/ec_sys/parameters/write_support 2>/dev/null)" = "Y" ]; then
      echo "warning: ec_sys is already loaded with write support; reboot to reload it read-only" >&2
    fi
    systemctl daemon-reload
    systemctl enable minispace-fand.service
    if [ "$restart_needed" -eq 1 ]; then
      systemctl restart minispace-fand.service
    else
      echo "minispace-fand.service already running with identical files and config - skipping restart"
    fi
    sleep 3
    if [ -s /run/minispace/fan_rpm ]; then
      echo "fan service running: $(cat /run/minispace/fan_rpm) RPM, battery $(cat /run/minispace/battery_temp 2>/dev/null || echo '?') C"
    else
      echo "service installed but no reading yet; check: journalctl -u minispace-fand" >&2
    fi
    ;;
  uninstall)
    systemctl disable --now minispace-fand.service 2>/dev/null || true
    rm -f "$UNIT" /etc/modprobe.d/minispace-ec_sys.conf /etc/modules-load.d/minispace-ec_sys.conf
    rm -rf "$LIB" /etc/minispace
    systemctl daemon-reload
    echo "fan service removed"
    ;;
  *)
    echo "usage: sudo $0 install|uninstall" >&2
    exit 1
    ;;
esac
