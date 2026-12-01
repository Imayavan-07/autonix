#!/usr/bin/env bash
# uninstall.sh - Remove Autonix systemd units and binaries.

set -euo pipefail

PURGE=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --purge)   PURGE=true; shift ;;
        -h|--help) echo "Usage: sudo ./uninstall.sh [--purge]"; exit 0 ;;
        *)         echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Error: Uninstall requires root (sudo ./uninstall.sh)." >&2
    exit 1
fi

systemctl disable --now autonix-monitor.timer 2>/dev/null || true
systemctl disable --now autonix-report.timer 2>/dev/null || true

rm -f /etc/systemd/system/autonix-monitor.service \
      /etc/systemd/system/autonix-monitor.timer \
      /etc/systemd/system/autonix-report.service \
      /etc/systemd/system/autonix-report.timer

systemctl daemon-reload

rm -f /usr/local/bin/autonix-monitor.sh /usr/local/bin/autonix-report.sh
rm -rf /usr/local/lib/autonix

if [[ "$PURGE" == "true" ]]; then
    rm -rf /etc/autonix /var/lib/autonix /var/log/autonix
    echo "Autonix uninstalled and all data/logs/reports purged."
else
    echo "Autonix uninstalled. Config (/etc/autonix), data (/var/lib/autonix), and logs (/var/log/autonix) preserved."
fi
