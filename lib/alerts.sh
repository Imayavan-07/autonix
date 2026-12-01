#!/usr/bin/env bash
# alerts.sh - Threshold alert logging, desktop notifications, and webhook dispatch.

emit_alert() {
    local severity="$1"
    local component="$2"
    local message="$3"
    local ts
    ts="$(autonix_timestamp)"

    local line="[$ts] [$severity] [$component] $message"
    if [[ -n "${AUTONIX_ALERT_LOG:-}" ]]; then
        printf '%s\n' "$line" >> "$AUTONIX_ALERT_LOG"
    fi
    log_warn "ALERT [$component]: $message"

    if [[ "${AUTONIX_DRY_RUN:-false}" == "true" ]]; then
        return 0
    fi

    if [[ "${NOTIFY_DESKTOP:-false}" == "true" ]] && command -v notify-send >/dev/null 2>&1; then
        notify-send "Autonix [$severity] - $component" "$message" 2>/dev/null || true
    fi

    if [[ -n "${WEBHOOK_URL:-}" ]] && command -v curl >/dev/null 2>&1; then
        local payload
        payload="$(jq -nc \
            --arg ts "$ts" \
            --arg sev "$severity" \
            --arg comp "$component" \
            --arg msg "$message" \
            --arg host "$(hostname -f 2>/dev/null || hostname)" \
            '{timestamp: $ts, severity: $sev, component: $comp, message: $msg, host: $host}')"
        curl -fsS -m 5 -H "Content-Type: application/json" -d "$payload" "$WEBHOOK_URL" >/dev/null 2>&1 || \
            log_warn "Failed to send webhook alert to $WEBHOOK_URL"
    fi
}
