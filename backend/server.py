#!/usr/bin/env python3
"""
Autonix Backend Server
Serves the ReactJS frontend, static HTML reports, and a JSON REST API
connected to the Bash monitoring, network-healing, report-generation, and
editable configuration system.
"""

from __future__ import annotations

import datetime as dt
import json
import mimetypes
import os
import re
import shlex
import subprocess
import threading
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

APP_ROOT = Path(__file__).resolve().parent.parent
FRONTEND_ROOT = APP_ROOT / "frontend"
FRONTEND_DIST = FRONTEND_ROOT / "dist"
BIN_DIR = APP_ROOT / "bin"
CONFIG_PATH = Path(os.environ.get("AUTONIX_CONFIG", APP_ROOT / "config" / "autonix.conf"))

DATA_DIR = Path(os.environ.get("AUTONIX_DATA_DIR", APP_ROOT / "state" / "data"))
LOG_DIR = Path(os.environ.get("AUTONIX_LOG_DIR", APP_ROOT / "state" / "logs"))
REPORT_DIR = Path(os.environ.get("AUTONIX_REPORT_DIR", APP_ROOT / "reports"))
STATE_DIR = Path(os.environ.get("AUTONIX_STATE_DIR", APP_ROOT / "state"))

PORT = int(os.environ.get("AUTONIX_PORT", "8080"))
HOST = os.environ.get("AUTONIX_HOST", "0.0.0.0")
INTERVAL_SEC = int(os.environ.get("AUTONIX_INTERVAL_SEC", "300"))
DEFAULT_DRY_RUN = os.environ.get("AUTONIX_DRY_RUN", "false").lower() == "true"

RUN_LOCK = threading.Lock()
CONFIG_LOCK = threading.Lock()

CONFIG_SCHEMA = {
    "CPU_WARN_PCT": {"type": "int", "min": 1, "max": 100, "default": 85},
    "MEM_WARN_PCT": {"type": "int", "min": 1, "max": 100, "default": 85},
    "DISK_WARN_PCT": {"type": "int", "min": 1, "max": 100, "default": 90},
    "DISK_MOUNTPOINTS": {"type": "array", "default": ["/"]},
    "PING_TARGETS": {"type": "array", "default": ["1.1.1.1", "8.8.8.8"]},
    "PING_COUNT": {"type": "int", "min": 1, "max": 20, "default": 3},
    "PING_TIMEOUT_SEC": {"type": "int", "min": 1, "max": 30, "default": 2},
    "PING_LOSS_WARN_PCT": {"type": "int", "min": 0, "max": 100, "default": 20},
    "PING_LATENCY_WARN_MS": {"type": "int", "min": 1, "max": 10000, "default": 200},
    "DNS_TEST_DOMAIN": {"type": "str", "default": "google.com"},
    "NET_INTERFACE": {"type": "str", "default": "auto"},
    "HEAL_ENABLED": {"type": "bool", "default": True},
    "HEAL_COOLDOWN_SEC": {"type": "int", "min": 0, "max": 86400, "default": 900},
    "HEAL_MAX_RETRIES": {"type": "int", "min": 1, "max": 10, "default": 2},
    "NOTIFY_DESKTOP": {"type": "bool", "default": False},
    "WEBHOOK_URL": {"type": "str", "default": ""},
    "REPORT_RETENTION_DAYS": {"type": "int", "min": 1, "max": 3650, "default": 30},
}

SAFE_TOKEN_RE = re.compile(r"^[A-Za-z0-9._:/-]+$")
SAFE_URL_RE = re.compile(r"^(|https?://[A-Za-z0-9._:/?#\[\]@!$&'()*+,;=%-]+)$")


def ensure_dirs() -> None:
    for d in (DATA_DIR, LOG_DIR, REPORT_DIR, STATE_DIR):
        d.mkdir(parents=True, exist_ok=True)


def get_static_dir() -> Path:
    return FRONTEND_DIST if FRONTEND_DIST.is_dir() else FRONTEND_ROOT


def build_subprocess_env() -> dict[str, str]:
    env = os.environ.copy()
    env["AUTONIX_DATA_DIR"] = str(DATA_DIR)
    env["AUTONIX_LOG_DIR"] = str(LOG_DIR)
    env["AUTONIX_REPORT_DIR"] = str(REPORT_DIR)
    env["AUTONIX_STATE_DIR"] = str(STATE_DIR)
    return env


def run_monitor(dry_run: bool = False, no_heal: bool = False) -> dict:
    cmd = [str(BIN_DIR / "autonix-monitor.sh"), "--local", "--config", str(CONFIG_PATH)]
    if dry_run:
        cmd.append("--dry-run")
    if no_heal:
        cmd.append("--no-heal")

    with RUN_LOCK:
        proc = subprocess.run(
            cmd,
            cwd=str(APP_ROOT),
            env=build_subprocess_env(),
            capture_output=True,
            text=True,
            timeout=60,
        )
    return {
        "ok": proc.returncode == 0,
        "returncode": proc.returncode,
        "stdout": proc.stdout.strip(),
        "stderr": proc.stderr.strip(),
    }


def run_report(target_date: str | None = None) -> dict:
    cmd = [str(BIN_DIR / "autonix-report.sh"), "--local", "--config", str(CONFIG_PATH)]
    if target_date and re.fullmatch(r"\d{4}-\d{2}-\d{2}", target_date):
        cmd.extend(["--date", target_date])

    with RUN_LOCK:
        proc = subprocess.run(
            cmd,
            cwd=str(APP_ROOT),
            env=build_subprocess_env(),
            capture_output=True,
            text=True,
            timeout=60,
        )
    return {
        "ok": proc.returncode == 0,
        "returncode": proc.returncode,
        "stdout": proc.stdout.strip(),
        "stderr": proc.stderr.strip(),
    }


def load_metrics(date_str: str) -> dict:
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date_str):
        date_str = dt.date.today().isoformat()

    metrics_file = DATA_DIR / f"metrics-{date_str}.jsonl"
    samples: list[dict] = []
    if metrics_file.is_file():
        with metrics_file.open("r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                try:
                    samples.append(json.loads(line))
                except json.JSONDecodeError:
                    continue

    latest = samples[-1] if samples else None
    cpus = [s.get("cpu", {}).get("pct", 0) for s in samples]
    mems = [s.get("memory", {}).get("pct", 0) for s in samples]
    disks = [s.get("disk", {}).get("max_pct", 0) for s in samples]
    rtts = [
        s.get("network", {}).get("ping_rtt_ms", -1)
        for s in samples
        if s.get("network", {}).get("ping_rtt_ms", -1) >= 0
    ]
    alerts_total = sum(int(s.get("alerts_triggered", 0)) for s in samples)
    heals_total = sum(
        1 for s in samples if s.get("heal_action") not in (None, "", "none")
    )

    summary = {
        "date": date_str,
        "sample_count": len(samples),
        "avg_cpu_pct": round(sum(cpus) / len(cpus), 1) if cpus else 0.0,
        "max_cpu_pct": round(max(cpus), 1) if cpus else 0.0,
        "avg_mem_pct": round(sum(mems) / len(mems), 1) if mems else 0.0,
        "max_mem_pct": round(max(mems), 1) if mems else 0.0,
        "max_disk_pct": max(disks) if disks else 0,
        "avg_rtt_ms": round(sum(rtts) / len(rtts), 1) if rtts else 0.0,
        "alerts_total": alerts_total,
        "heals_total": heals_total,
    }
    return {"summary": summary, "latest": latest, "samples": samples[-120:]}


def load_logs(log_type: str, limit: int) -> list[str]:
    filename = "alerts.log" if log_type == "alerts" else "autonix.log"
    path = LOG_DIR / filename
    if not path.is_file():
        return []
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        lines = [ln.rstrip("\n") for ln in fh if ln.strip()]
    return list(reversed(lines[-limit:]))


def list_reports() -> list[dict]:
    reports = []
    if not REPORT_DIR.is_dir():
        return reports
    for p in sorted(REPORT_DIR.glob("*.html"), reverse=True):
        stat = p.stat()
        reports.append(
            {
                "name": p.name,
                "url": f"/reports/{p.name}",
                "size_bytes": stat.st_size,
                "modified": dt.datetime.fromtimestamp(stat.st_mtime).isoformat(timespec="seconds"),
            }
        )
    return reports


def parse_config() -> dict:
    cfg = {k: spec["default"] for k, spec in CONFIG_SCHEMA.items()}
    if not CONFIG_PATH.is_file():
        return cfg

    with CONFIG_LOCK:
        content = CONFIG_PATH.read_text(encoding="utf-8", errors="replace")

    for raw in content.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip()
        if k not in CONFIG_SCHEMA:
            continue
        spec = CONFIG_SCHEMA[k]
        if spec["type"] == "int":
            try:
                cfg[k] = int(v)
            except ValueError:
                pass
        elif spec["type"] == "bool":
            cfg[k] = v.lower() == "true"
        elif spec["type"] == "array":
            inner = v.strip()
            if inner.startswith("(") and inner.endswith(")"):
                inner = inner[1:-1].strip()
            try:
                items = shlex.split(inner)
                if items:
                    cfg[k] = items
            except ValueError:
                pass
        else:
            cfg[k] = v.strip('"').strip("'")
    return cfg


def validate_and_save_config(incoming: dict) -> tuple[bool, dict | str]:
    current = parse_config()
    updated: dict = {}

    for key, spec in CONFIG_SCHEMA.items():
        val = incoming.get(key, current[key])
        t = spec["type"]

        if t == "int":
            try:
                ival = int(val)
            except (TypeError, ValueError):
                return False, f"{key} must be an integer."
            if ival < spec["min"] or ival > spec["max"]:
                return False, f"{key} must be between {spec['min']} and {spec['max']}."
            updated[key] = ival

        elif t == "bool":
            if isinstance(val, bool):
                updated[key] = val
            elif isinstance(val, str) and val.lower() in ("true", "false"):
                updated[key] = val.lower() == "true"
            else:
                return False, f"{key} must be a boolean."

        elif t == "array":
            if isinstance(val, str):
                items = [x.strip() for x in val.split(",") if x.strip()]
            elif isinstance(val, list):
                items = [str(x).strip() for x in val if str(x).strip()]
            else:
                return False, f"{key} must be a list of strings."
            if not items:
                return False, f"{key} cannot be empty."
            for item in items:
                if not SAFE_TOKEN_RE.match(item):
                    return False, f"Invalid item '{item}' in {key}."
            updated[key] = items

        else:
            sval = str(val).strip()
            if key == "WEBHOOK_URL":
                if not SAFE_URL_RE.match(sval):
                    return False, "WEBHOOK_URL must be empty or a valid http(s) URL."
            else:
                if not sval or not SAFE_TOKEN_RE.match(sval):
                    return False, f"Invalid value for {key}."
            updated[key] = sval

    def fmt_arr(items: list[str]) -> str:
        return "(" + " ".join(f'"{x}"' for x in items) + ")"

    lines = [
        "# Autonix Configuration File",
        "# ==========================",
        "# Thresholds, targets, healing behavior, and alerting options.",
        "",
        "# Resource warning thresholds (percentages) - Alert-only",
        f"CPU_WARN_PCT={updated['CPU_WARN_PCT']}",
        f"MEM_WARN_PCT={updated['MEM_WARN_PCT']}",
        f"DISK_WARN_PCT={updated['DISK_WARN_PCT']}",
        f"DISK_MOUNTPOINTS={fmt_arr(updated['DISK_MOUNTPOINTS'])}",
        "",
        "# Network monitoring targets",
        f"PING_TARGETS={fmt_arr(updated['PING_TARGETS'])}",
        f"PING_COUNT={updated['PING_COUNT']}",
        f"PING_TIMEOUT_SEC={updated['PING_TIMEOUT_SEC']}",
        f"PING_LOSS_WARN_PCT={updated['PING_LOSS_WARN_PCT']}",
        f"PING_LATENCY_WARN_MS={updated['PING_LATENCY_WARN_MS']}",
        "",
        f"DNS_TEST_DOMAIN=\"{updated['DNS_TEST_DOMAIN']}\"",
        "",
        "# Interface to monitor (\"auto\" detects default route interface)",
        f"NET_INTERFACE=\"{updated['NET_INTERFACE']}\"",
        "",
        "# Network self-healing settings (Network-only healing)",
        f"HEAL_ENABLED={'true' if updated['HEAL_ENABLED'] else 'false'}",
        f"HEAL_COOLDOWN_SEC={updated['HEAL_COOLDOWN_SEC']}",
        f"HEAL_MAX_RETRIES={updated['HEAL_MAX_RETRIES']}",
        "",
        "# Alerting options",
        f"NOTIFY_DESKTOP={'true' if updated['NOTIFY_DESKTOP'] else 'false'}",
        f"WEBHOOK_URL=\"{updated['WEBHOOK_URL']}\"",
        "",
        "# Report settings",
        f"REPORT_RETENTION_DAYS={updated['REPORT_RETENTION_DAYS']}",
        "",
    ]

    with CONFIG_LOCK:
        CONFIG_PATH.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = CONFIG_PATH.with_suffix(".conf.tmp")
        tmp_path.write_text("\n".join(lines), encoding="utf-8")
        tmp_path.replace(CONFIG_PATH)

    return True, updated


class AutonixHandler(BaseHTTPRequestHandler):
    server_version = "AutonixHTTP/1.1"

    def log_message(self, format: str, *args) -> None:
        pass

    def _send_json(self, payload: dict | list, status: int = HTTPStatus.OK) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_file(self, path: Path) -> None:
        if not path.is_file():
            self.send_error(HTTPStatus.NOT_FOUND, "File not found")
            return
        ctype, _ = mimetypes.guess_type(str(path))
        if not ctype:
            ctype = "application/octet-stream"
        data = path.read_bytes()
        self.send_response(HTTPStatus.OK)
        self.send_header(
            "Content-Type",
            f"{ctype}; charset=utf-8" if ctype.startswith("text/") or ctype == "application/javascript" else ctype,
        )
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _read_json_body(self) -> dict:
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length <= 0:
            return {}
        raw = self.rfile.read(min(length, 65536))
        try:
            return json.loads(raw.decode("utf-8"))
        except json.JSONDecodeError:
            return {}

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path
        qs = parse_qs(parsed.query)

        if path == "/api/health":
            self._send_json(
                {
                    "status": "ok",
                    "timestamp": dt.datetime.now().isoformat(timespec="seconds"),
                    "interval_sec": INTERVAL_SEC,
                }
            )
            return

        if path == "/api/metrics":
            date_str = qs.get("date", [dt.date.today().isoformat()])[0]
            self._send_json(load_metrics(date_str))
            return

        if path == "/api/logs":
            log_type = qs.get("type", ["autonix"])[0]
            limit = min(int(qs.get("limit", ["80"])[0]), 500)
            self._send_json({"type": log_type, "lines": load_logs(log_type, limit)})
            return

        if path == "/api/reports":
            self._send_json({"reports": list_reports()})
            return

        if path == "/api/config":
            self._send_json({"config": parse_config()})
            return

        if path.startswith("/reports/"):
            rel = path[len("/reports/"):]
            if not rel or "/" in rel or ".." in rel:
                self.send_error(HTTPStatus.BAD_REQUEST, "Invalid report path")
                return
            self._send_file(REPORT_DIR / rel)
            return

        static_dir = get_static_dir()
        if path == "/" or path == "":
            self._send_file(static_dir / "index.html")
            return

        safe_rel = path.lstrip("/")
        if ".." in safe_rel:
            self.send_error(HTTPStatus.BAD_REQUEST, "Invalid path")
            return
        target = static_dir / safe_rel
        if target.is_file():
            self._send_file(target)
        else:
            # SPA fallback to index.html for unknown frontend routes
            self._send_file(static_dir / "index.html")

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path
        body = self._read_json_body()

        if path == "/api/monitor/run":
            dry_run = bool(body.get("dry_run", DEFAULT_DRY_RUN))
            no_heal = bool(body.get("no_heal", False))
            res = run_monitor(dry_run=dry_run, no_heal=no_heal)
            metrics = load_metrics(dt.date.today().isoformat())
            self._send_json(
                {**res, "latest": metrics["latest"], "summary": metrics["summary"]},
                status=HTTPStatus.OK if res["ok"] else HTTPStatus.INTERNAL_SERVER_ERROR,
            )
            return

        if path == "/api/report/generate":
            target_date = body.get("date")
            res = run_report(target_date=target_date)
            self._send_json(
                {**res, "reports": list_reports()},
                status=HTTPStatus.OK if res["ok"] else HTTPStatus.INTERNAL_SERVER_ERROR,
            )
            return

        if path == "/api/config":
            ok, result = validate_and_save_config(body.get("config", body))
            if ok:
                self._send_json({"ok": True, "config": result})
            else:
                self._send_json({"ok": False, "error": result}, status=HTTPStatus.BAD_REQUEST)
            return

        self.send_error(HTTPStatus.NOT_FOUND, "Endpoint not found")

    def do_PUT(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path == "/api/config":
            body = self._read_json_body()
            ok, result = validate_and_save_config(body.get("config", body))
            if ok:
                self._send_json({"ok": True, "config": result})
            else:
                self._send_json({"ok": False, "error": result}, status=HTTPStatus.BAD_REQUEST)
            return
        self.send_error(HTTPStatus.NOT_FOUND, "Endpoint not found")


def scheduler_loop(stop_event: threading.Event) -> None:
    """Autonomous background monitor & daily report loop (used in Docker/standalone)."""
    last_report_date = ""
    today = dt.date.today().isoformat()
    if not (DATA_DIR / f"metrics-{today}.jsonl").exists():
        run_monitor(dry_run=DEFAULT_DRY_RUN)
        run_report(today)
        last_report_date = today

    if INTERVAL_SEC <= 0:
        return

    while not stop_event.wait(INTERVAL_SEC):
        try:
            run_monitor(dry_run=DEFAULT_DRY_RUN)
            cur_date = dt.date.today().isoformat()
            if cur_date != last_report_date:
                yesterday = (dt.date.today() - dt.timedelta(days=1)).isoformat()
                if (DATA_DIR / f"metrics-{yesterday}.jsonl").exists():
                    run_report(yesterday)
                run_report(cur_date)
                last_report_date = cur_date
        except Exception as exc:
            print(f"[Autonix scheduler error] {exc}", flush=True)


def main() -> None:
    ensure_dirs()
    stop_event = threading.Event()
    sched_thread = threading.Thread(target=scheduler_loop, args=(stop_event,), daemon=True)
    sched_thread.start()

    server = ThreadingHTTPServer((HOST, PORT), AutonixHandler)
    print(f"Autonix server listening on http://{HOST}:{PORT}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        stop_event.set()
        server.server_close()


if __name__ == "__main__":
    main()
