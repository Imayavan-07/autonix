#!/usr/bin/env bash
# metrics.sh - System & network metric collectors for Autonix.

collect_cpu_usage() {
    local line1 line2
    read -r _ u1 n1 s1 i1 w1 q1 sq1 st1 _ < /proc/stat
    sleep 0.5
    read -r _ u2 n2 s2 i2 w2 q2 sq2 st2 _ < /proc/stat

    local idle1=$((i1 + w1))
    local idle2=$((i2 + w2))
    local non_idle1=$((u1 + n1 + s1 + q1 + sq1 + st1))
    local non_idle2=$((u2 + n2 + s2 + q2 + sq2 + st2))

    local total1=$((idle1 + non_idle1))
    local total2=$((idle2 + non_idle2))

    local total_diff=$((total2 - total1))
    local idle_diff=$((idle2 - idle1))

    if [[ $total_diff -le 0 ]]; then
        echo "0.0"
        return
    fi

    awk -v td="$total_diff" -v id="$idle_diff" 'BEGIN { printf "%.1f", ((td - id) * 100.0) / td }'
}

collect_load_avg() {
    awk '{print $1, $2, $3}' /proc/loadavg
}

collect_memory_metrics() {
    # Outputs: total_mb used_mb avail_mb pct swap_pct
    awk '
    /^MemTotal:/     { total = $2 }
    /^MemAvailable:/ { avail = $2 }
    /^SwapTotal:/    { stotal = $2 }
    /^SwapFree:/     { sfree = $2 }
    END {
        used = total - avail
        pct = (total > 0) ? (used * 100.0 / total) : 0
        spct = (stotal > 0) ? ((stotal - sfree) * 100.0 / stotal) : 0
        printf "%.0f %.0f %.0f %.1f %.1f\n", total/1024, used/1024, avail/1024, pct, spct
    }' /proc/meminfo
}

collect_disk_metrics() {
    # Checks configured DISK_MOUNTPOINTS and returns max_pct + summary JSON array
    local max_pct=0
    local mount_json="[]"
    local entries=()

    for mp in "${DISK_MOUNTPOINTS[@]}"; do
        if [[ -d "$mp" ]]; then
            local line
            line="$(df -P -BM "$mp" | awk 'NR==2 {print $2, $3, $4, $5}')"
            local size used avail pct_str pct
            read -r size used avail pct_str <<< "$line"
            pct="${pct_str%%%}"
            size="${size%M}"
            used="${used%M}"
            avail="${avail%M}"
            if [[ "$pct" -gt "$max_pct" ]]; then
                max_pct="$pct"
            fi
            entries+=("{\"mount\":\"${mp}\",\"size_mb\":${size},\"used_mb\":${used},\"avail_mb\":${avail},\"pct\":${pct}}")
        fi
    done

    if [[ ${#entries[@]} -gt 0 ]]; then
        local joined
        joined="$(IFS=,; echo "${entries[*]}")"
        mount_json="[${joined}]"
    fi

    echo "${max_pct}|${mount_json}"
}

detect_network_interface() {
    if [[ "${NET_INTERFACE:-auto}" != "auto" && -n "${NET_INTERFACE:-}" ]]; then
        echo "$NET_INTERFACE"
        return
    fi

    local iface=""
    if command -v ip >/dev/null 2>&1; then
        iface="$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')"
    fi

    if [[ -z "$iface" ]]; then
        for dev in /sys/class/net/*; do
            local name
            name="$(basename "$dev")"
            if [[ "$name" != "lo" ]]; then
                iface="$name"
                break
            fi
        done
    fi

    echo "${iface:-lo}"
}

collect_interface_stats() {
    local iface="$1"
    local operstate="unknown"
    local rx_bytes=0
    local tx_bytes=0

    if [[ -f "/sys/class/net/${iface}/operstate" ]]; then
        operstate="$(cat "/sys/class/net/${iface}/operstate" 2>/dev/null || echo "unknown")"
    fi
    if [[ -f "/sys/class/net/${iface}/statistics/rx_bytes" ]]; then
        rx_bytes="$(cat "/sys/class/net/${iface}/statistics/rx_bytes" 2>/dev/null || echo 0)"
    fi
    if [[ -f "/sys/class/net/${iface}/statistics/tx_bytes" ]]; then
        tx_bytes="$(cat "/sys/class/net/${iface}/statistics/tx_bytes" 2>/dev/null || echo 0)"
    fi

    echo "${operstate} ${rx_bytes} ${tx_bytes}"
}

collect_ping_metrics() {
    # Tests PING_TARGETS, returns: loss_pct avg_ms reachable_count total_count
    local total=${#PING_TARGETS[@]}
    local reachable=0
    local loss_sum=0
    local rtt_sum=0
    local rtt_count=0

    for target in "${PING_TARGETS[@]}"; do
        local out loss rtt
        out="$(ping -c "${PING_COUNT:-3}" -W "${PING_TIMEOUT_SEC:-2}" -q "$target" 2>/dev/null || true)"
        loss="$(echo "$out" | awk -F',' '/packet loss/ {for(i=1;i<=NF;i++) if($i ~ /packet loss/) {gsub(/[^0-9.]/,"",$i); print $i; exit}}')"
        rtt="$(echo "$out" | awk -F'/' '/rtt|round-trip/ {print $5; exit}')"

        if [[ -z "$loss" ]]; then
            loss=100
        fi
        loss_sum="$(awk -v a="$loss_sum" -v b="$loss" 'BEGIN {printf "%.1f", a+b}')"

        if [[ -n "$rtt" ]]; then
            reachable=$((reachable + 1))
            rtt_sum="$(awk -v a="$rtt_sum" -v b="$rtt" 'BEGIN {printf "%.2f", a+b}')"
            rtt_count=$((rtt_count + 1))
        fi
    done

    local avg_loss avg_rtt
    if [[ $total -gt 0 ]]; then
        avg_loss="$(awk -v s="$loss_sum" -v n="$total" 'BEGIN {printf "%.1f", s/n}')"
    else
        avg_loss="0.0"
    fi

    if [[ $rtt_count -gt 0 ]]; then
        avg_rtt="$(awk -v s="$rtt_sum" -v n="$rtt_count" 'BEGIN {printf "%.1f", s/n}')"
    else
        avg_rtt="-1"
    fi

    echo "${avg_loss} ${avg_rtt} ${reachable} ${total}"
}

check_dns_resolution() {
    local domain="${DNS_TEST_DOMAIN:-google.com}"
    if command -v getent >/dev/null 2>&1; then
        if getent ahosts "$domain" >/dev/null 2>&1; then
            echo "ok"
            return
        fi
    elif command -v host >/dev/null 2>&1; then
        if host -W 2 "$domain" >/dev/null 2>&1; then
            echo "ok"
            return
        fi
    fi
    echo "fail"
}

collect_active_sockets() {
    if command -v ss >/dev/null 2>&1; then
        ss -tunH 2>/dev/null | wc -l | tr -d ' '
    else
        echo "0"
    fi
}
