# Autonix — Network Monitoring & Self-Healer

**Autonix** is a lightweight, Bash-based Linux system and network monitoring tool with automated **network-only self-healing**, **self-contained HTML reporting**, and **systemd** timer integration.

## Features

- **Continuous Monitoring (`autonix-monitor.sh`)**:
  - **CPU**: Usage percentage via `/proc/stat` and 1/5/15-minute load averages (`/proc/loadavg`).
  - **Memory**: Total, used, available, and swap usage via `/proc/meminfo`.
  - **Disk**: Usage across configured mountpoints via `df -P`.
  - **Network**: Auto-detected default interface, link operstate, RX/TX bytes, ICMP ping latency & packet loss, DNS resolution check, and active socket count (`ss`).
- **Network-Only Self-Healing (`lib/healer.sh`)**:
  - Tiered recovery when network health fails: interface link up, DNS cache flush (`resolvectl`), DHCP lease renewal, and network service restart (`NetworkManager` / `systemd-networkd` / `networking`).
  - Protected by configurable cooldowns (`HEAL_COOLDOWN_SEC`) and a `--dry-run` mode.
  - CPU, memory, and disk breaches are **alert-only** (logged + optional desktop notification / webhook).
- **Self-Contained HTML Reports (`autonix-report.sh`)**:
  - Daily archived reports (`reports/YYYY-MM-DD.html`) with inline SVG sparklines, KPI cards, mountpoint breakdown, alert log, and healing timeline.
  - `reports/latest.html` snapshot and `reports/index.html` archive browser.
  - Zero external CDN dependencies; works offline in light or dark mode.
- **systemd Integration**:
  - `autonix-monitor.timer` runs every 5 minutes.
  - `autonix-report.timer` runs daily at midnight (`OnCalendar=daily`, `Persistent=true`).

## Project Structure

```text
autonix/
├── bin/
│   ├── autonix-monitor.sh   # Main monitor & network healer entrypoint
│   └── autonix-report.sh    # HTML report & archive generator
├── config/
│   └── autonix.conf         # Thresholds, targets, cooldowns, alerts
├── lib/
│   ├── common.sh            # Path resolution, config loader, logging
│   ├── metrics.sh           # CPU, memory, disk, network collectors
│   ├── healer.sh            # Network-only tiered self-healing engine
│   └── alerts.sh            # Alert logging, notify-send, webhook
├── systemd/
│   ├── autonix-monitor.service
│   ├── autonix-monitor.timer
│   ├── autonix-report.service
│   └── autonix-report.timer
├── tests/
│   └── test_autonix.sh      # Automated test suite
├── install.sh               # System-wide or --local installer
└── uninstall.sh             # Clean uninstaller
```

## Quick Start

### Local Mode (No `sudo` required)
```bash
./install.sh --local
./bin/autonix-monitor.sh --local --dry-run
./bin/autonix-report.sh --local
```
Open `reports/latest.html` or `reports/index.html` in your browser.

### System-Wide Installation (with systemd)
```bash
sudo ./install.sh
```
Check timer status and logs:
```bash
systemctl list-timers 'autonix-*'
journalctl -u autonix-monitor.service -n 50
```
System-wide reports are written to `/var/lib/autonix/reports/`, metrics to `/var/lib/autonix/data/`, and logs to `/var/log/autonix/`.

### Uninstall
```bash
sudo ./uninstall.sh          # Preserves config, logs, and reports
sudo ./uninstall.sh --purge  # Removes everything
```

## Running Tests
```bash
./tests/test_autonix.sh
```

## Web Dashboard & Docker

Autonix includes a **ReactJS (Vite)** operations dashboard (`frontend/`) connected to a lightweight Python REST API (`backend/server.py`) that triggers checks, streams metrics/logs, serves daily HTML reports, and lets you **edit all `autonix.conf` settings directly from the UI**.

### Run with Docker Compose (Recommended)
```bash
sudo docker compose up -d --build
```
Open `http://localhost:8080`. Metrics, logs, HTML reports, and configuration edits persist in `./state`, `./reports`, and `./config/autonix.conf`.

### Local Development (React + Python Backend)
```bash
# Terminal 1: Start Python API backend
python3 backend/server.py

# Terminal 2: Start Vite React dev server (proxies /api & /reports to :8080)
cd frontend && npm install && npm run dev
```
# autonix
