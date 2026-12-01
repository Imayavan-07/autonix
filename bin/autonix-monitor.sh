#!/usr/bin/env bash
# autonix-monitor.sh - Continuous system & network monitor + network healer.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -d "${SCRIPT_DIR}/../lib" && -f "${SCRIPT_DIR}/../lib/common.sh" ]]; then
    PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
    LIB_DIR="${PROJECT_ROOT}/lib"
elif [[ -d "/usr/local/lib/autonix" ]]; then
    PROJECT_ROOT="/var/lib/autonix"
    LIB_DIR="/usr/local/lib/autonix"
else
    echo "Error: Cannot locate Autonix lib directory." >&2
    exit 1
fi

# shellcheck source=/dev/null
source "${LIB_DIR}/common.sh"
# shellcheck source=/dev/null
source "${LIB_DIR}/metrics.sh"
# shellcheck source=/dev/null
source "${LIB_DIR}/alerts.sh"
# shellcheck source=/dev/null
source "${LIB_DIR}/healer.sh"

usage() {
    cat <<'EOF'
Usage: autonix-monitor.sh [OPTIONS]

Options:
  --local           Use local workspace state/logs/reports directories
  --dry-run         Simulate healing actions & alerts without modifying system
  --no-heal         Disable automated network healing for this run
  --config <path>   Path to custom autonix.conf
  -h, --help        Show this help message
EOF
}

LOCAL_MODE=false
DRY_RUN=false
NO_HEAL=false
CUSTOM_CONFIG=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --local)    LOCAL_MODE=true; shift ;;
        --dry-run)  DRY_RUN=true; shift ;;
        --no-heal)  NO_HEAL=true; shift ;;
        --config)   CUSTOM_CONFIG="${2:-}"; shift 2 ;;
        -h|--help)  usage; exit 0 ;;
        *)          echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

autonix_init_paths "$PROJECT_ROOT" "$LOCAL_MODE"
autonix_load_config "$CUSTOM_CONFIG"
AUTONIX_DRY_RUN="$DRY_RUN"

if [[ "$NO_HEAL" == "true" ]]; then
    HEAL_ENABLED=false
fi

autonix_require_cmds jq awk df ip ping

# Collect metrics
ts="$(autonix_timestamp)"
today="$(autonix_date)"
hostname_val="$(hostname -f 2>/dev/null || hostname)"

cpu_pct="$(collect_cpu_usage)"
read -r load1 load5 load15 <<< "$(collect_load_avg)"
read -r mem_total mem_used mem_avail mem_pct swap_pct <<< "$(collect_memory_metrics)"
disk_raw="$(collect_disk_metrics)"
disk_max_pct="${disk_raw%%|*}"
disk_mounts_json="${disk_raw#*|}"

iface="$(detect_network_interface)"
read -r operstate rx_bytes tx_bytes <<< "$(collect_interface_stats "$iface")"
read -r ping_loss ping_rtt ping_reachable ping_total <<< "$(collect_ping_metrics)"
dns_status="$(check_dns_resolution)"
active_sockets="$(collect_active_sockets)"

# Evaluate thresholds (CPU, Memory, Disk -> Alert-only)
alerts_triggered=0

if awk -v v="$cpu_pct" -v t="$CPU_WARN_PCT" 'BEGIN {exit !(v >= t)}'; then
    emit_alert "WARN" "CPU" "CPU usage ${cpu_pct}% >= threshold ${CPU_WARN_PCT}% (load: ${load1})"
    alerts_triggered=$((alerts_triggered + 1))
fi

if awk -v v="$mem_pct" -v t="$MEM_WARN_PCT" 'BEGIN {exit !(v >= t)}'; then
    emit_alert "WARN" "MEMORY" "Memory usage ${mem_pct}% (${mem_used}/${mem_total} MB) >= threshold ${MEM_WARN_PCT}%"
    alerts_triggered=$((alerts_triggered + 1))
fi

if [[ "$disk_max_pct" -ge "$DISK_WARN_PCT" ]]; then
    emit_alert "WARN" "DISK" "Disk usage ${disk_max_pct}% >= threshold ${DISK_WARN_PCT}%"
    alerts_triggered=$((alerts_triggered + 1))
fi

# Evaluate Network Health -> Alert + Network-only Self-Healing
network_unhealthy=false
heal_action="none"

if [[ "$operstate" != "up" && "$iface" != "lo" ]]; then
    emit_alert "ERROR" "NETWORK" "Interface ${iface} is ${operstate}"
    alerts_triggered=$((alerts_triggered + 1))
    network_unhealthy=true
fi

if [[ "$dns_status" != "ok" ]]; then
    emit_alert "ERROR" "DNS" "DNS resolution failed for ${DNS_TEST_DOMAIN}"
    alerts_triggered=$((alerts_triggered + 1))
    network_unhealthy=true
fi

if [[ "$ping_reachable" -eq 0 ]]; then
    emit_alert "ERROR" "NETWORK" "All ping targets unreachable (${PING_TARGETS[*]})"
    alerts_triggered=$((alerts_triggered + 1))
    network_unhealthy=true
elif awk -v v="$ping_loss" -v t="$PING_LOSS_WARN_PCT" 'BEGIN {exit !(v >= t)}'; then
    emit_alert "WARN" "NETWORK" "Packet loss ${ping_loss}% >= threshold ${PING_LOSS_WARN_PCT}%"
    alerts_triggered=$((alerts_triggered + 1))
fi

if [[ "$ping_rtt" != "-1" ]] && awk -v v="$ping_rtt" -v t="$PING_LATENCY_WARN_MS" 'BEGIN {exit !(v >= t)}'; then
    emit_alert "WARN" "NETWORK" "Ping latency ${ping_rtt}ms >= threshold ${PING_LATENCY_WARN_MS}ms"
    alerts_triggered=$((alerts_triggered + 1))
fi

if [[ "$network_unhealthy" == "true" ]]; then
    heal_action="$(heal_network "$iface" "$operstate" "$dns_status" "$ping_reachable" || echo "none")"
fi

# Append structured JSONL metric record
metrics_file="${AUTONIX_DATA_DIR}/metrics-${today}.jsonl"
jq -nc \
    --arg ts "$ts" \
    --arg host "$hostname_val" \
    --argjson cpu_pct "$cpu_pct" \
    --arg load1 "$load1" \
    --arg load5 "$load5" \
    --arg load15 "$load15" \
    --argjson mem_total_mb "$mem_total" \
    --argjson mem_used_mb "$mem_used" \
    --argjson mem_avail_mb "$mem_avail" \
    --argjson mem_pct "$mem_pct" \
    --argjson swap_pct "$swap_pct" \
    --argjson disk_max_pct "$disk_max_pct" \
    --argjson disk_mounts "$disk_mounts_json" \
    --arg iface "$iface" \
    --arg operstate "$operstate" \
    --argjson rx_bytes "$rx_bytes" \
    --argjson tx_bytes "$tx_bytes" \
    --argjson ping_loss_pct "$ping_loss" \
    --argjson ping_rtt_ms "$ping_rtt" \
    --argjson ping_reachable "$ping_reachable" \
    --argjson ping_total "$ping_total" \
    --arg dns_status "$dns_status" \
    --argjson active_sockets "$active_sockets" \
    --argjson alerts_triggered "$alerts_triggered" \
    --arg heal_action "${heal_action:-none}" \
    '{
        timestamp: $ts,
        host: $host,
        cpu: { pct: $cpu_pct, load1: $load1, load5: $load5, load15: $load15 },
        memory: { total_mb: $mem_total_mb, used_mb: $mem_used_mb, avail_mb: $mem_avail_mb, pct: $mem_pct, swap_pct: $swap_pct },
        disk: { max_pct: $disk_max_pct, mounts: $disk_mounts },
        network: {
            iface: $iface, operstate: $operstate,
            rx_bytes: $rx_bytes, tx_bytes: $tx_bytes,
            ping_loss_pct: $ping_loss_pct, ping_rtt_ms: $ping_rtt_ms,
            ping_reachable: $ping_reachable, ping_total: $ping_total,
            dns_status: $dns_status, active_sockets: $active_sockets
        },
        alerts_triggered: $alerts_triggered,
        heal_action: $heal_action
    }' >> "$metrics_file"

log_info "Sample recorded: CPU=${cpu_pct}% MEM=${mem_pct}% DISK=${disk_max_pct}% NET=${iface}(${operstate}, rtt=${ping_rtt}ms, loss=${ping_loss}%, dns=${dns_status}) HEAL=${heal_action:-none}"
