#!/usr/bin/env bash
# common.sh - Shared utilities, path resolution, config loading, and logging.

set -euo pipefail

# Default thresholds and settings (overridden by autonix.conf)
CPU_WARN_PCT=85
MEM_WARN_PCT=85
DISK_WARN_PCT=90
DISK_MOUNTPOINTS=("/")
PING_TARGETS=("1.1.1.1" "8.8.8.8")
PING_COUNT=3
PING_TIMEOUT_SEC=2
PING_LOSS_WARN_PCT=20
PING_LATENCY_WARN_MS=200
DNS_TEST_DOMAIN="google.com"
NET_INTERFACE="auto"
HEAL_ENABLED=true
HEAL_COOLDOWN_SEC=900
HEAL_MAX_RETRIES=2
NOTIFY_DESKTOP=false
WEBHOOK_URL=""
REPORT_RETENTION_DAYS=30

AUTONIX_DRY_RUN=false
AUTONIX_LOCAL=false

autonix_init_paths() {
    local project_root="$1"
    local local_mode="${2:-false}"

    if [[ "$local_mode" == "true" ]] || [[ "${EUID:-$(id -u)}" -ne 0 && -z "${AUTONIX_SYSTEM_MODE:-}" ]]; then
        AUTONIX_LOCAL=true
        AUTONIX_DATA_DIR="${AUTONIX_DATA_DIR:-${project_root}/state/data}"
        AUTONIX_LOG_DIR="${AUTONIX_LOG_DIR:-${project_root}/state/logs}"
        AUTONIX_REPORT_DIR="${AUTONIX_REPORT_DIR:-${project_root}/reports}"
        AUTONIX_STATE_DIR="${AUTONIX_STATE_DIR:-${project_root}/state}"
        AUTONIX_DEFAULT_CONF="${project_root}/config/autonix.conf"
    else
        AUTONIX_LOCAL=false
        AUTONIX_DATA_DIR="${AUTONIX_DATA_DIR:-/var/lib/autonix/data}"
        AUTONIX_LOG_DIR="${AUTONIX_LOG_DIR:-/var/log/autonix}"
        AUTONIX_REPORT_DIR="${AUTONIX_REPORT_DIR:-/var/lib/autonix/reports}"
        AUTONIX_STATE_DIR="${AUTONIX_STATE_DIR:-/var/lib/autonix}"
        AUTONIX_DEFAULT_CONF="/etc/autonix/autonix.conf"
    fi

    mkdir -p "$AUTONIX_DATA_DIR" "$AUTONIX_LOG_DIR" "$AUTONIX_REPORT_DIR" "$AUTONIX_STATE_DIR"
    AUTONIX_LOG_FILE="${AUTONIX_LOG_DIR}/autonix.log"
    AUTONIX_ALERT_LOG="${AUTONIX_LOG_DIR}/alerts.log"
    AUTONIX_HEAL_STATE="${AUTONIX_STATE_DIR}/healer.state"
}

autonix_load_config() {
    local conf_path="${1:-$AUTONIX_DEFAULT_CONF}"
    if [[ -f "$conf_path" ]]; then
        # shellcheck source=/dev/null
        source "$conf_path"
    fi
}

autonix_timestamp() {
    date '+%Y-%m-%dT%H:%M:%S%z'
}

autonix_date() {
    date '+%Y-%m-%d'
}

autonix_log() {
    local level="$1"
    shift
    local msg="$*"
    local ts
    ts="$(autonix_timestamp)"
    local line="[$ts] [$level] $msg"
    if [[ -n "${AUTONIX_LOG_FILE:-}" ]]; then
        printf '%s\n' "$line" >> "$AUTONIX_LOG_FILE"
    fi
    printf '%s\n' "$line" >&2
}

log_info()  { autonix_log "INFO"  "$@"; }
log_warn()  { autonix_log "WARN"  "$@"; }
log_error() { autonix_log "ERROR" "$@"; }
log_heal()  { autonix_log "HEAL"  "$@"; }

autonix_require_cmds() {
    local missing=()
    for cmd in "$@"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing required commands: ${missing[*]}"
        return 1
    fi
}
