#!/usr/bin/env bash
# autonix-report.sh - Self-contained HTML report & archive generator for Autonix.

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

usage() {
    cat <<'EOF'
Usage: autonix-report.sh [OPTIONS]

Options:
  --local             Use local workspace state/logs/reports directories
  --date YYYY-MM-DD   Generate report for specific date (default: today)
  --yesterday         Generate report for yesterday (used by midnight timer)
  --config <path>     Path to custom autonix.conf
  -h, --help          Show this help message
EOF
}

LOCAL_MODE=false
TARGET_DATE="$(date '+%Y-%m-%d')"
CUSTOM_CONFIG=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --local)      LOCAL_MODE=true; shift ;;
        --date)       TARGET_DATE="${2:-}"; shift 2 ;;
        --yesterday)  TARGET_DATE="$(date -d 'yesterday' '+%Y-%m-%d')"; shift ;;
        --config)     CUSTOM_CONFIG="${2:-}"; shift 2 ;;
        -h|--help)    usage; exit 0 ;;
        *)            echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

autonix_init_paths "$PROJECT_ROOT" "$LOCAL_MODE"
autonix_load_config "$CUSTOM_CONFIG"
autonix_require_cmds jq awk

METRICS_FILE="${AUTONIX_DATA_DIR}/metrics-${TARGET_DATE}.jsonl"
REPORT_FILE="${AUTONIX_REPORT_DIR}/${TARGET_DATE}.html"
LATEST_FILE="${AUTONIX_REPORT_DIR}/latest.html"
INDEX_FILE="${AUTONIX_REPORT_DIR}/index.html"

html_escape() {
    sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'
}

generate_svg_sparkline() {
    # Args: values_space_separated color max_val unit
    local values="$1"
    local color="$2"
    local fixed_max="${3:-0}"
    local width=360
    local height=72

    if [[ -z "$values" ]]; then
        printf '<svg viewBox="0 0 %d %d" class="sparkline"><text x="10" y="40" fill="#8b949e" font-size="12">No data</text></svg>' "$width" "$height"
        return
    fi

    awk -v vals="$values" -v col="$color" -v fmax="$fixed_max" -v w="$width" -v h="$height" '
    BEGIN {
        n = split(vals, arr, " ")
        if (n == 0) {
            printf "<svg viewBox=\"0 0 %d %d\" class=\"sparkline\"></svg>", w, h
            exit
        }
        maxv = (fmax > 0) ? fmax : 1
        minv = 0
        for (i = 1; i <= n; i++) {
            v = arr[i] + 0
            if (v < 0) v = 0
            if (fmax <= 0 && v > maxv) maxv = v
        }
        if (maxv <= minv) maxv = minv + 1

        pad = 6
        uw = w - 2 * pad
        uh = h - 2 * pad
        pts = ""
        area = ""
        for (i = 1; i <= n; i++) {
            v = arr[i] + 0
            if (v < 0) v = 0
            x = (n == 1) ? w / 2 : pad + ((i - 1) * uw) / (n - 1)
            y = pad + uh - ((v - minv) / (maxv - minv)) * uh
            pt = sprintf("%.1f,%.1f", x, y)
            pts = (pts == "") ? pt : pts " " pt
        }
        if (n == 1) {
            pts = sprintf("%.1f,%.1f %.1f,%.1f", pad, y, w - pad, y)
        }
        area = sprintf("%.1f,%.1f %s %.1f,%.1f", pad, h - pad, pts, w - pad, h - pad)
        printf "<svg viewBox=\"0 0 %d %d\" class=\"sparkline\" preserveAspectRatio=\"none\">", w, h
        printf "<polygon points=\"%s\" fill=\"%s\" fill-opacity=\"0.14\"/>", area, col
        printf "<polyline points=\"%s\" fill=\"none\" stroke=\"%s\" stroke-width=\"2.2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>", pts, col
        printf "</svg>"
    }'
}

# Compute summary statistics from JSONL
SAMPLE_COUNT=0
HOST_NAME="$(hostname -f 2>/dev/null || hostname)"
AVG_CPU="0.0"; MAX_CPU="0.0"
AVG_MEM="0.0"; MAX_MEM="0.0"
MAX_DISK="0"
AVG_RTT="0.0"; MAX_RTT="0.0"
AVG_LOSS="0.0"
ALERT_COUNT=0
HEAL_COUNT=0
NET_UP_PCT="100.0"
CPU_SERIES=""; MEM_SERIES=""; DISK_SERIES=""; RTT_SERIES=""
LATEST_MOUNTS_HTML="<tr><td colspan=\"5\" class=\"muted\">No mount data recorded</td></tr>"
SAMPLES_ROWS_HTML="<tr><td colspan=\"7\" class=\"muted\">No samples recorded for ${TARGET_DATE}</td></tr>"

if [[ -f "$METRICS_FILE" && -s "$METRICS_FILE" ]]; then
    SAMPLE_COUNT="$(wc -l < "$METRICS_FILE" | tr -d ' ')"
    HOST_NAME="$(jq -r '.host' "$METRICS_FILE" | tail -n 1)"

    read -r AVG_CPU MAX_CPU AVG_MEM MAX_MEM MAX_DISK AVG_RTT MAX_RTT AVG_LOSS ALERT_COUNT HEAL_COUNT NET_UP_PCT <<< "$(
        jq -rs '
            def avg(arr): if (arr | length) == 0 then 0 else ((arr | add) / (arr | length)) end;
            def round1: (. * 10 | round) / 10;
            . as $rows |
            ($rows | map(.cpu.pct)) as $cpus |
            ($rows | map(.memory.pct)) as $mems |
            ($rows | map(.disk.max_pct)) as $disks |
            ($rows | map(.network.ping_rtt_ms | select(. >= 0))) as $rtts |
            ($rows | map(.network.ping_loss_pct)) as $losses |
            ($rows | map(select(.network.ping_reachable > 0 and .network.dns_status == "ok")) | length) as $up |
            [
                (avg($cpus) | round1),
                ($cpus | max // 0 | round1),
                (avg($mems) | round1),
                ($mems | max // 0 | round1),
                ($disks | max // 0),
                (avg($rtts) | round1),
                (if ($rtts | length) == 0 then 0 else ($rtts | max | round1) end),
                (avg($losses) | round1),
                ($rows | map(.alerts_triggered) | add // 0),
                ($rows | map(select(.heal_action != "none" and .heal_action != "")) | length),
                (if ($rows | length) == 0 then 100 else (($up * 100.0 / ($rows | length)) | round1) end)
            ] | @tsv
        ' "$METRICS_FILE"
    )"

    CPU_SERIES="$(jq -r '.cpu.pct' "$METRICS_FILE" | tr '\n' ' ')"
    MEM_SERIES="$(jq -r '.memory.pct' "$METRICS_FILE" | tr '\n' ' ')"
    DISK_SERIES="$(jq -r '.disk.max_pct' "$METRICS_FILE" | tr '\n' ' ')"
    RTT_SERIES="$(jq -r 'if .network.ping_rtt_ms < 0 then 0 else .network.ping_rtt_ms end' "$METRICS_FILE" | tr '\n' ' ')"

    LATEST_MOUNTS_HTML="$(jq -r '
        .disk.mounts[]? |
        "<tr><td><code>\(.mount)</code></td><td>\(.size_mb) MB</td><td>\(.used_mb) MB</td><td>\(.avail_mb) MB</td><td><span class=\"badge \(if .pct >= 90 then "badge-err" elif .pct >= 75 then "badge-warn" else "badge-ok" end)\">\(.pct)%</span></td></tr>"
    ' <(tail -n 1 "$METRICS_FILE"))"
    if [[ -z "$LATEST_MOUNTS_HTML" ]]; then
        LATEST_MOUNTS_HTML="<tr><td colspan=\"5\" class=\"muted\">No mount data recorded</td></tr>"
    fi

    SAMPLES_ROWS_HTML="$(tail -n 50 "$METRICS_FILE" | jq -r '
        "<tr>" +
        "<td>\(.timestamp | split("T")[1] | split("+")[0] | split("-")[0])</td>" +
        "<td>\(.cpu.pct)%</td>" +
        "<td>\(.memory.pct)%</td>" +
        "<td>\(.disk.max_pct)%</td>" +
        "<td>\(.network.iface) (\(.network.operstate))</td>" +
        "<td>\(if .network.ping_rtt_ms < 0 then "timeout" else "\(.network.ping_rtt_ms) ms" end) / \(.network.ping_loss_pct)%</td>" +
        "<td><span class=\"badge \(if .heal_action != "none" then "badge-heal" elif .alerts_triggered > 0 then "badge-warn" else "badge-ok" end)\">\(.heal_action)</span></td>" +
        "</tr>"
    ' | tac)"
fi

SVG_CPU="$(generate_svg_sparkline "$CPU_SERIES" "#38bdf8" 100)"
SVG_MEM="$(generate_svg_sparkline "$MEM_SERIES" "#a78bfa" 100)"
SVG_DISK="$(generate_svg_sparkline "$DISK_SERIES" "#f59e0b" 100)"
SVG_RTT="$(generate_svg_sparkline "$RTT_SERIES" "#34d399" 0)"

# Extract alerts and healing events for TARGET_DATE
ALERTS_HTML="<li class=\"muted\">No alerts recorded for ${TARGET_DATE}.</li>"
if [[ -f "$AUTONIX_ALERT_LOG" ]]; then
    matched_alerts="$(grep "^\[${TARGET_DATE}" "$AUTONIX_ALERT_LOG" | tail -n 50 | html_escape || true)"
    if [[ -n "$matched_alerts" ]]; then
        ALERTS_HTML=""
        while IFS= read -r line; do
            ALERTS_HTML+="<li><code>${line}</code></li>"
        done <<< "$matched_alerts"
    fi
fi

HEAL_HTML="<li class=\"muted\">No network healing actions recorded for ${TARGET_DATE}.</li>"
if [[ -f "$AUTONIX_LOG_FILE" ]]; then
    matched_heals="$(grep "^\[${TARGET_DATE}.*\[HEAL\]" "$AUTONIX_LOG_FILE" | tail -n 50 | html_escape || true)"
    if [[ -n "$matched_heals" ]]; then
        HEAL_HTML=""
        while IFS= read -r line; do
            HEAL_HTML+="<li><code>${line}</code></li>"
        done <<< "$matched_heals"
    fi
fi

GENERATED_AT="$(autonix_timestamp)"

cat > "$REPORT_FILE" <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Autonix Health Report — ${TARGET_DATE}</title>
<style>
  :root {
    --bg: #0d1117; --surface: #161b22; --border: #30363d;
    --text: #e6edf3; --muted: #8b949e; --accent: #38bdf8;
    --ok: #238636; --ok-bg: rgba(35,134,54,.18);
    --warn: #d29922; --warn-bg: rgba(210,153,34,.18);
    --err: #f85149; --err-bg: rgba(248,81,73,.18);
    --heal: #a78bfa; --heal-bg: rgba(167,139,250,.18);
  }
  @media (prefers-color-scheme: light) {
    :root {
      --bg: #f6f8fa; --surface: #ffffff; --border: #d0d7de;
      --text: #1f2328; --muted: #656d76; --accent: #0969da;
      --ok: #1a7f37; --ok-bg: rgba(26,127,55,.12);
      --warn: #9a6700; --warn-bg: rgba(154,103,0,.12);
      --err: #cf222e; --err-bg: rgba(207,34,46,.12);
      --heal: #8250df; --heal-bg: rgba(130,80,223,.12);
    }
  }
  * { box-sizing: border-box; }
  body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: var(--bg); color: var(--text); line-height: 1.5; }
  .container { max-width: 1200px; margin: 0 auto; padding: 24px 20px 48px; }
  header { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 12px; border-bottom: 1px solid var(--border); padding-bottom: 16px; margin-bottom: 24px; }
  h1 { margin: 0; font-size: 1.5rem; }
  h2 { font-size: 1.1rem; margin: 28px 0 12px; }
  .meta { color: var(--muted); font-size: 0.875rem; }
  .nav a { color: var(--accent); text-decoration: none; font-size: 0.9rem; margin-left: 14px; }
  .nav a:hover { text-decoration: underline; }
  .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: 14px; }
  .card { background: var(--surface); border: 1px solid var(--border); border-radius: 10px; padding: 16px; }
  .kpi-label { font-size: 0.8rem; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; }
  .kpi-val { font-size: 1.6rem; font-weight: 700; margin: 4px 0; }
  .kpi-sub { font-size: 0.82rem; color: var(--muted); }
  .sparkline { width: 100%; height: 68px; display: block; margin-top: 8px; }
  table { width: 100%; border-collapse: collapse; background: var(--surface); border: 1px solid var(--border); border-radius: 10px; overflow: hidden; font-size: 0.875rem; }
  th, td { padding: 10px 12px; text-align: left; border-bottom: 1px solid var(--border); }
  th { color: var(--muted); font-weight: 600; font-size: 0.8rem; text-transform: uppercase; }
  tr:last-child td { border-bottom: none; }
  .badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 0.75rem; font-weight: 600; }
  .badge-ok { background: var(--ok-bg); color: var(--ok); }
  .badge-warn { background: var(--warn-bg); color: var(--warn); }
  .badge-err { background: var(--err-bg); color: var(--err); }
  .badge-heal { background: var(--heal-bg); color: var(--heal); }
  ul.log-list { list-style: none; padding: 14px 16px; margin: 0; background: var(--surface); border: 1px solid var(--border); border-radius: 10px; max-height: 260px; overflow-y: auto; }
  ul.log-list li { margin-bottom: 6px; font-size: 0.82rem; word-break: break-all; }
  .muted { color: var(--muted); }
  code { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
</style>
</head>
<body>
<div class="container">
  <header>
    <div>
      <h1>Autonix System &amp; Network Health Report</h1>
      <div class="meta">Host: <strong>${HOST_NAME}</strong> &middot; Date: <strong>${TARGET_DATE}</strong> &middot; Samples: <strong>${SAMPLE_COUNT}</strong> &middot; Generated: ${GENERATED_AT}</div>
    </div>
    <nav class="nav">
      <a href="index.html">Report Archive</a>
      <a href="latest.html">Latest Report</a>
    </nav>
  </header>

  <section class="grid">
    <div class="card">
      <div class="kpi-label">CPU Usage</div>
      <div class="kpi-val">${AVG_CPU}%</div>
      <div class="kpi-sub">Peak: ${MAX_CPU}% &middot; Warn &ge; ${CPU_WARN_PCT}%</div>
      ${SVG_CPU}
    </div>
    <div class="card">
      <div class="kpi-label">Memory Usage</div>
      <div class="kpi-val">${AVG_MEM}%</div>
      <div class="kpi-sub">Peak: ${MAX_MEM}% &middot; Warn &ge; ${MEM_WARN_PCT}%</div>
      ${SVG_MEM}
    </div>
    <div class="card">
      <div class="kpi-label">Disk Usage (Max)</div>
      <div class="kpi-val">${MAX_DISK}%</div>
      <div class="kpi-sub">Warn &ge; ${DISK_WARN_PCT}%</div>
      ${SVG_DISK}
    </div>
    <div class="card">
      <div class="kpi-label">Network Latency</div>
      <div class="kpi-val">${AVG_RTT} ms</div>
      <div class="kpi-sub">Peak: ${MAX_RTT} ms &middot; Loss: ${AVG_LOSS}% &middot; Up: ${NET_UP_PCT}%</div>
      ${SVG_RTT}
    </div>
  </section>

  <section class="grid" style="margin-top: 14px;">
    <div class="card">
      <div class="kpi-label">Threshold Alerts</div>
      <div class="kpi-val">${ALERT_COUNT}</div>
      <div class="kpi-sub">CPU / Memory / Disk / Network</div>
    </div>
    <div class="card">
      <div class="kpi-label">Network Healing Actions</div>
      <div class="kpi-val">${HEAL_COUNT}</div>
      <div class="kpi-sub">Automated network recovery cycles</div>
    </div>
  </section>

  <h2>Disk Mountpoints (Latest Snapshot)</h2>
  <table>
    <thead><tr><th>Mount</th><th>Size</th><th>Used</th><th>Available</th><th>Usage</th></tr></thead>
    <tbody>${LATEST_MOUNTS_HTML}</tbody>
  </table>

  <h2>Network Healing Log (${TARGET_DATE})</h2>
  <ul class="log-list">${HEAL_HTML}</ul>

  <h2>Alerts Log (${TARGET_DATE})</h2>
  <ul class="log-list">${ALERTS_HTML}</ul>

  <h2>Recent Samples (Newest First, up to 50)</h2>
  <table>
    <thead><tr><th>Time</th><th>CPU</th><th>Memory</th><th>Disk</th><th>Interface</th><th>Ping RTT / Loss</th><th>Healing</th></tr></thead>
    <tbody>${SAMPLES_ROWS_HTML}</tbody>
  </table>
</div>
</body>
</html>
EOF

cp "$REPORT_FILE" "$LATEST_FILE"

# Generate index.html archive browser
ARCHIVE_ROWS=""
for f in $(ls -1r "${AUTONIX_REPORT_DIR}"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].html 2>/dev/null || true); do
    bname="$(basename "$f")"
    rdate="${bname%.html}"
    mfile="${AUTONIX_DATA_DIR}/metrics-${rdate}.jsonl"
    scount=0
    acount=0
    hcount=0
    if [[ -f "$mfile" && -s "$mfile" ]]; then
        scount="$(wc -l < "$mfile" | tr -d ' ')"
        acount="$(jq -rs 'map(.alerts_triggered) | add // 0' "$mfile")"
        hcount="$(jq -rs 'map(select(.heal_action != "none" and .heal_action != "")) | length' "$mfile")"
    fi
    ARCHIVE_ROWS+="<tr><td><a href=\"${bname}\">${rdate}</a></td><td>${scount}</td><td><span class=\"badge $( [[ $acount -gt 0 ]] && echo "badge-warn" || echo "badge-ok" )\">${acount}</span></td><td><span class=\"badge $( [[ $hcount -gt 0 ]] && echo "badge-heal" || echo "badge-ok" )\">${hcount}</span></td></tr>"
done

if [[ -z "$ARCHIVE_ROWS" ]]; then
    ARCHIVE_ROWS="<tr><td colspan=\"4\" class=\"muted\">No daily reports generated yet.</td></tr>"
fi

cat > "$INDEX_FILE" <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Autonix Report Archive</title>
<style>
  :root { --bg: #0d1117; --surface: #161b22; --border: #30363d; --text: #e6edf3; --muted: #8b949e; --accent: #38bdf8; --ok: #238636; --ok-bg: rgba(35,134,54,.18); --warn: #d29922; --warn-bg: rgba(210,153,34,.18); --heal: #a78bfa; --heal-bg: rgba(167,139,250,.18); }
  @media (prefers-color-scheme: light) { :root { --bg: #f6f8fa; --surface: #ffffff; --border: #d0d7de; --text: #1f2328; --muted: #656d76; --accent: #0969da; --ok: #1a7f37; --ok-bg: rgba(26,127,55,.12); --warn: #9a6700; --warn-bg: rgba(154,103,0,.12); --heal: #8250df; --heal-bg: rgba(130,80,223,.12); } }
  body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: var(--bg); color: var(--text); }
  .container { max-width: 900px; margin: 0 auto; padding: 28px 20px; }
  header { display: flex; justify-content: space-between; align-items: center; border-bottom: 1px solid var(--border); padding-bottom: 14px; margin-bottom: 22px; }
  h1 { margin: 0; font-size: 1.45rem; }
  a { color: var(--accent); text-decoration: none; }
  a:hover { text-decoration: underline; }
  table { width: 100%; border-collapse: collapse; background: var(--surface); border: 1px solid var(--border); border-radius: 10px; overflow: hidden; font-size: 0.9rem; }
  th, td { padding: 12px 14px; text-align: left; border-bottom: 1px solid var(--border); }
  th { color: var(--muted); font-size: 0.8rem; text-transform: uppercase; }
  tr:last-child td { border-bottom: none; }
  .badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 0.75rem; font-weight: 600; }
  .badge-ok { background: var(--ok-bg); color: var(--ok); }
  .badge-warn { background: var(--warn-bg); color: var(--warn); }
  .badge-heal { background: var(--heal-bg); color: var(--heal); }
  .muted { color: var(--muted); }
</style>
</head>
<body>
<div class="container">
  <header>
    <div>
      <h1>Autonix Daily Report Archive</h1>
      <div class="muted">Host: ${HOST_NAME} &middot; Updated: ${GENERATED_AT}</div>
    </div>
    <a href="latest.html">View Latest Report &rarr;</a>
  </header>
  <table>
    <thead><tr><th>Date</th><th>Samples</th><th>Alerts</th><th>Healing Actions</th></tr></thead>
    <tbody>${ARCHIVE_ROWS}</tbody>
  </table>
</div>
</body>
</html>
EOF

log_info "Generated HTML reports: ${REPORT_FILE}, ${LATEST_FILE}, ${INDEX_FILE}"
