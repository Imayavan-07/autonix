#!/usr/bin/env bash
# install.sh - Install Autonix system-wide with systemd timers, or verify local mode.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<'EOF'
Usage: sudo ./install.sh [OPTIONS]

Options:
  --local    Skip system-wide installation; make scripts executable for local mode
  -h, --help Show this help message
EOF
}

LOCAL_ONLY=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --local)   LOCAL_ONLY=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *)         echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

chmod +x "${SCRIPT_DIR}"/bin/*.sh "${SCRIPT_DIR}"/lib/*.sh "${SCRIPT_DIR}"/install.sh "${SCRIPT_DIR}"/uninstall.sh
if [[ -f "${SCRIPT_DIR}/tests/test_autonix.sh" ]]; then
    chmod +x "${SCRIPT_DIR}/tests/test_autonix.sh"
fi

if [[ "$LOCAL_ONLY" == "true" ]]; then
    mkdir -p "${SCRIPT_DIR}/state/data" "${SCRIPT_DIR}/state/logs" "${SCRIPT_DIR}/reports"
    echo "Local mode initialized. Run:"
    echo "  ./bin/autonix-monitor.sh --local --dry-run"
    echo "  ./bin/autonix-report.sh --local"
    exit 0
fi

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Error: System-wide installation requires root (use sudo ./install.sh or ./install.sh --local)." >&2
    exit 1
fi

install -d -m 0755 /usr/local/lib/autonix /usr/local/bin /etc/autonix \
    /var/lib/autonix/data /var/lib/autonix/reports /var/log/autonix

install -m 0644 "${SCRIPT_DIR}"/lib/*.sh /usr/local/lib/autonix/
install -m 0755 "${SCRIPT_DIR}/bin/autonix-monitor.sh" /usr/local/bin/autonix-monitor.sh
install -m 0755 "${SCRIPT_DIR}/bin/autonix-report.sh" /usr/local/bin/autonix-report.sh

if [[ ! -f /etc/autonix/autonix.conf ]]; then
    install -m 0644 "${SCRIPT_DIR}/config/autonix.conf" /etc/autonix/autonix.conf
else
    echo "Preserving existing /etc/autonix/autonix.conf"
fi

install -m 0644 "${SCRIPT_DIR}/systemd/autonix-monitor.service" /etc/systemd/system/
install -m 0644 "${SCRIPT_DIR}/systemd/autonix-monitor.timer" /etc/systemd/system/
install -m 0644 "${SCRIPT_DIR}/systemd/autonix-report.service" /etc/systemd/system/
install -m 0644 "${SCRIPT_DIR}/systemd/autonix-report.timer" /etc/systemd/system/

systemctl daemon-reload
systemctl enable --now autonix-monitor.timer
systemctl enable --now autonix-report.timer

echo "Autonix installed and systemd timers enabled."
systemctl list-timers 'autonix-*' --no-pager || true
