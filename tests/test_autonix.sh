#!/usr/bin/env bash
# test_autonix.sh - Automated test suite for Autonix.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PASS=0
FAIL=0

assert_eq() {
    local actual="$1" expected="$2" msg="$3"
    if [[ "$actual" == "$expected" ]]; then
        echo "[PASS] $msg"
        PASS=$((PASS + 1))
    else
        echo "[FAIL] $msg (expected '$expected', got '$actual')"
        FAIL=$((FAIL + 1))
    fi
}

assert_file_contains() {
    local file="$1" pattern="$2" msg="$3"
    if [[ -f "$file" ]] && grep -q "$pattern" "$file"; then
        echo "[PASS] $msg"
        PASS=$((PASS + 1))
    else
        echo "[FAIL] $msg (pattern '$pattern' not found in $file)"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== 1. Bash Syntax Checks ==="
for f in "${ROOT_DIR}"/bin/*.sh "${ROOT_DIR}"/lib/*.sh "${ROOT_DIR}"/install.sh "${ROOT_DIR}"/uninstall.sh; do
    if bash -n "$f"; then
        echo "[PASS] syntax ok: $(basename "$f")"
        PASS=$((PASS + 1))
    else
        echo "[FAIL] syntax error: $f"
        FAIL=$((FAIL + 1))
    fi
done

echo "=== 2. Monitor Execution (Isolated Local Dry-Run) ==="
export AUTONIX_DATA_DIR="${TMP_DIR}/data"
export AUTONIX_LOG_DIR="${TMP_DIR}/logs"
export AUTONIX_REPORT_DIR="${TMP_DIR}/reports"
export AUTONIX_STATE_DIR="${TMP_DIR}/state"

"${ROOT_DIR}/bin/autonix-monitor.sh" --local --dry-run

TODAY="$(date '+%Y-%m-%d')"
METRICS_FILE="${TMP_DIR}/data/metrics-${TODAY}.jsonl"
assert_eq "$( [[ -f "$METRICS_FILE" ]] && echo yes || echo no )" "yes" "Metrics JSONL file created"

LINE_COUNT="$(wc -l < "$METRICS_FILE" | tr -d ' ')"
assert_eq "$LINE_COUNT" "1" "One metric sample recorded"

HAS_KEYS="$(jq -r 'has("timestamp") and has("cpu") and has("memory") and has("disk") and has("network")' "$METRICS_FILE")"
assert_eq "$HAS_KEYS" "true" "JSONL record contains required top-level keys"

echo "=== 3. Network Healing Dry-Run & Cooldown ==="
# Force a simulated network failure via custom config with unreachable ping target & invalid DNS
TEST_CONF="${TMP_DIR}/test.conf"
cat > "$TEST_CONF" <<'EOF'
CPU_WARN_PCT=85
MEM_WARN_PCT=85
DISK_WARN_PCT=90
DISK_MOUNTPOINTS=("/")
PING_TARGETS=("192.0.2.1")
PING_COUNT=1
PING_TIMEOUT_SEC=1
PING_LOSS_WARN_PCT=20
PING_LATENCY_WARN_MS=200
DNS_TEST_DOMAIN="nonexistent.invalid.example"
NET_INTERFACE="auto"
HEAL_ENABLED=true
HEAL_COOLDOWN_SEC=900
NOTIFY_DESKTOP=false
WEBHOOK_URL=""
EOF

"${ROOT_DIR}/bin/autonix-monitor.sh" --local --dry-run --config "$TEST_CONF"
assert_file_contains "${TMP_DIR}/logs/autonix.log" "\[DRY-RUN\]" "Dry-run healing logged"
assert_file_contains "${TMP_DIR}/logs/alerts.log" "ALERT\|NETWORK\|DNS" "Alert logged on network failure"

# Second run immediately should hit cooldown
"${ROOT_DIR}/bin/autonix-monitor.sh" --local --dry-run --config "$TEST_CONF"
assert_file_contains "${TMP_DIR}/logs/autonix.log" "Healer cooldown active" "Healer cooldown enforced on second run"

echo "=== 4. HTML Report & Archive Generation ==="
"${ROOT_DIR}/bin/autonix-report.sh" --local --date "$TODAY"

REPORT_HTML="${TMP_DIR}/reports/${TODAY}.html"
LATEST_HTML="${TMP_DIR}/reports/latest.html"
INDEX_HTML="${TMP_DIR}/reports/index.html"

assert_file_contains "$REPORT_HTML" "Autonix System &amp; Network Health Report" "Daily HTML report title present"
assert_file_contains "$REPORT_HTML" "<svg viewBox=" "Inline SVG sparkline charts rendered"
assert_file_contains "$LATEST_HTML" "Autonix System &amp; Network Health Report" "latest.html generated"
assert_file_contains "$INDEX_HTML" "${TODAY}.html" "index.html links to daily report"

echo "=== Summary: ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
