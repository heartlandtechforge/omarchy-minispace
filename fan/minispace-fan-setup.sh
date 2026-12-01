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

[ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 1; }

case "${1:-}" in
  install)
    owner="${SUDO_USER:-}"
    [ -n "$owner" ] && [ "$owner" != "root" ] || { echo "run via sudo from your own account" >&2; exit 1; }
    install -d -m 0755 -o root -g root /etc/minispace
    printf 'uid=%s\n' "$(id -u "$owner")" > /etc/minispace/fand.conf
    chmod 0644 /etc/minispace/fand.conf
    install -d -m 0755 -o root -g root "$LIB"
    install -m 0644 -o root -g root "$HERE/minispace-fand.py" "$LIB/minispace-fand.py"
    install -m 0644 -o root -g root "$HERE/minispace-fand.service" "$UNIT"
    systemctl daemon-reload
    systemctl enable minispace-fand.service
    systemctl restart minispace-fand.service
    sleep 3
    if [ -s /run/minispace/fan_rpm ]; then
      echo "fan service running: $(cat /run/minispace/fan_rpm) RPM"
    else
      echo "service installed but no reading yet; check: journalctl -u minispace-fand" >&2
    fi
    ;;
  uninstall)
    systemctl disable --now minispace-fand.service 2>/dev/null || true
    rm -f "$UNIT"
    rm -rf "$LIB" /etc/minispace
    systemctl daemon-reload
    echo "fan service removed"
    ;;
  *)
    echo "usage: sudo $0 install|uninstall" >&2
    exit 1
    ;;
esac
