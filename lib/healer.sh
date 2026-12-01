#!/usr/bin/env bash
# healer.sh - Network-only self-healing engine with cooldowns & dry-run mode.

healer_can_run() {
    local now epoch_last=0
    now="$(date +%s)"

    if [[ -f "${AUTONIX_HEAL_STATE:-}" ]]; then
        epoch_last="$(cat "$AUTONIX_HEAL_STATE" 2>/dev/null || echo 0)"
    fi

    local elapsed=$((now - epoch_last))
    if [[ $elapsed -lt ${HEAL_COOLDOWN_SEC:-900} ]]; then
        local remaining=$((HEAL_COOLDOWN_SEC - elapsed))
        log_info "Healer cooldown active (${remaining}s remaining); skipping automated healing."
        return 1
    fi
    return 0
}

healer_record_run() {
    date +%s > "${AUTONIX_HEAL_STATE}"
}

healer_exec() {
    local desc="$1"
    shift
    if [[ "${AUTONIX_DRY_RUN:-false}" == "true" ]]; then
        log_heal "[DRY-RUN] Would execute ($desc): $*"
        return 0
    fi

    log_heal "Executing ($desc): $*"
    if "$@" >/dev/null 2>&1; then
        log_heal "Succeeded ($desc)"
        return 0
    else
        log_warn "Command failed ($desc): $*"
        return 1
    fi
}

heal_network() {
    local iface="$1"
    local operstate="$2"
    local dns_status="$3"
    local ping_reachable="$4"

    if [[ "${HEAL_ENABLED:-true}" != "true" ]]; then
        log_info "Network self-healing is disabled in config."
        return 0
    fi

    if ! healer_can_run; then
        return 0
    fi

    local actions_taken=()

    # Tier 1: Interface link down
    if [[ "$operstate" != "up" && "$iface" != "lo" ]]; then
        if command -v nmcli >/dev/null 2>&1; then
            healer_exec "nmcli connect $iface" nmcli device connect "$iface" || true
        elif command -v ip >/dev/null 2>&1; then
            healer_exec "ip link up $iface" ip link set "$iface" up || true
        fi
        actions_taken+=("interface_up:${iface}")
    fi

    # Tier 2: DNS resolution failure
    if [[ "$dns_status" != "ok" ]]; then
        if command -v resolvectl >/dev/null 2>&1; then
            healer_exec "flush DNS cache" resolvectl flush-caches || true
        elif command -v systemd-resolve >/dev/null 2>&1; then
            healer_exec "flush DNS cache" systemd-resolve --flush-caches || true
        fi
        actions_taken+=("dns_flush")
    fi

    # Tier 3 & 4: Connectivity / ping failure -> DHCP renew & network service restart
    if [[ "$ping_reachable" -eq 0 ]]; then
        if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
            healer_exec "reapply nmcli $iface" nmcli device reapply "$iface" || \
            healer_exec "restart NetworkManager" systemctl restart NetworkManager || true
            actions_taken+=("networkmanager_recover")
        elif systemctl is-active --quiet systemd-networkd 2>/dev/null; then
            if command -v networkctl >/dev/null 2>&1; then
                healer_exec "networkctl renew $iface" networkctl renew "$iface" || true
            fi
            healer_exec "restart systemd-networkd" systemctl restart systemd-networkd || true
            actions_taken+=("networkd_recover")
        elif systemctl is-active --quiet networking 2>/dev/null; then
            healer_exec "restart networking" systemctl restart networking || true
            actions_taken+=("networking_restart")
        elif command -v dhclient >/dev/null 2>&1; then
            healer_exec "renew DHCP via dhclient" dhclient -r "$iface" && healer_exec "request DHCP" dhclient "$iface" || true
            actions_taken+=("dhcp_renew")
        fi
    fi

    if [[ ${#actions_taken[@]} -gt 0 ]]; then
        healer_record_run
        local summary
        summary="$(IFS=,; echo "${actions_taken[*]}")"
        log_heal "Network healing cycle completed: ${summary}"
        echo "$summary"
    else
        echo "none"
    fi
}
