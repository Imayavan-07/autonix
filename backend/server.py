#!/usr/bin/env python3
"""
Autonix Backend Server
Serves the custom frontend dashboard, static HTML reports, and a JSON REST API
connected to the Bash monitoring, network-healing, and report-generation scripts.
"""

from __future__ import annotations

import datetime as dt
import json
import mimetypes
import os
import re
import subprocess
import threading
import time
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

APP_ROOT = Path(__file__).resolve().parent.parent
FRONTEND_DIR = APP_ROOT / "frontend"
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


def ensure_dirs() -> None:
    for d in (DATA_DIR, LOG_DIR, REPORT_DIR, STATE_DIR):
        d.mkdir(parents=True, exist_ok=True)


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


def parse_config() -> dict[str, str]:
    cfg: dict[str, str] = {}
    if not CONFIG_PATH.is_file():
        return cfg
    with CONFIG_PATH.open("r", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            cfg[k.strip()] = v.strip().strip('"')
    return cfg


class AutonixHandler(BaseHTTPRequestHandler):
    server_version = "AutonixHTTP/1.0"

    def log_message(self, format: str, *args) -> None:
        # Keep stdout clean; only log errors or startup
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
        self.send_header("Content-Type", f"{ctype}; charset=utf-8" if ctype.startswith("text/") or ctype == "application/javascript" else ctype)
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

        # Frontend static files
        if path == "/" or path == "":
            self._send_file(FRONTEND_DIR / "index.html")
            return

        safe_rel = path.lstrip("/")
        if ".." in safe_rel:
            self.send_error(HTTPStatus.BAD_REQUEST, "Invalid path")
            return
        target = FRONTEND_DIR / safe_rel
        if target.is_file():
            self._send_file(target)
        else:
            self.send_error(HTTPStatus.NOT_FOUND, "Not found")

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

        self.send_error(HTTPStatus.NOT_FOUND, "Endpoint not found")


def scheduler_loop(stop_event: threading.Event) -> None:
    """Autonomous background monitor & daily report loop (used in Docker/standalone)."""
    last_report_date = ""
    # Run an initial sample & report on startup if none exist for today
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
