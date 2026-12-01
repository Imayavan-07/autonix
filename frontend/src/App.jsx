import React, { useCallback, useEffect, useState } from "react";
import Sparkline from "./components/Sparkline.jsx";
import ConfigModal from "./components/ConfigModal.jsx";

function formatBytes(bytes) {
  if (!Number.isFinite(bytes) || bytes <= 0) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  const idx = Math.min(Math.floor(Math.log(bytes) / Math.log(1024)), units.length - 1);
  return `${(bytes / 1024 ** idx).toFixed(1)} ${units[idx]}`;
}

export default function App() {
  const [online, setOnline] = useState(true);
  const [dryRun, setDryRun] = useState(true);
  const [refreshMs, setRefreshMs] = useState(10000);
  const [activeLog, setActiveLog] = useState("autonix");
  const [theme, setTheme] = useState(() => localStorage.getItem("autonix-theme") || "dark");

  const [metrics, setMetrics] = useState({ summary: { sample_count: 0, date: "" }, latest: null, samples: [] });
  const [reports, setReports] = useState([]);
  const [logs, setLogs] = useState([]);
  const [config, setConfig] = useState(null);

  const [configOpen, setConfigOpen] = useState(false);
  const [runningCheck, setRunningCheck] = useState(false);
  const [generatingReport, setGeneratingReport] = useState(false);
  const [banner, setBanner] = useState(null);

  useEffect(() => {
    document.documentElement.setAttribute("data-theme", theme);
    localStorage.setItem("autonix-theme", theme);
  }, [theme]);

  const showBanner = useCallback((msg, type = "ok") => {
    setBanner({ msg, type });
    setTimeout(() => setBanner(null), 5000);
  }, []);

  const refreshAll = useCallback(async () => {
    try {
      const [mRes, rRes, lRes, cRes] = await Promise.all([
        fetch("/api/metrics"),
        fetch("/api/reports"),
        fetch(`/api/logs?type=${encodeURIComponent(activeLog)}&limit=80`),
        fetch("/api/config"),
      ]);
      if (!mRes.ok || !rRes.ok || !lRes.ok || !cRes.ok) throw new Error("API error");

      const [mData, rData, lData, cData] = await Promise.all([
        mRes.json(),
        rRes.json(),
        lRes.json(),
        cRes.json(),
      ]);
      setOnline(true);
      setMetrics(mData);
      setReports(rData.reports || []);
      setLogs(lData.lines || []);
      setConfig(cData.config || null);
    } catch {
      setOnline(false);
    }
  }, [activeLog]);

  useEffect(() => {
    refreshAll();
  }, [refreshAll]);

  useEffect(() => {
    if (refreshMs <= 0) return undefined;
    const id = setInterval(refreshAll, refreshMs);
    return () => clearInterval(id);
  }, [refreshMs, refreshAll]);

  const handleRunCheck = async () => {
    setRunningCheck(true);
    try {
      const res = await fetch("/api/monitor/run", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ dry_run: dryRun }),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.stderr || "Health check failed");
      showBanner("Health check completed and recorded.", "ok");
      await refreshAll();
    } catch (err) {
      showBanner(`Check failed: ${err.message}`, "err");
    } finally {
      setRunningCheck(false);
    }
  };

  const handleGenerateReport = async () => {
    setGeneratingReport(true);
    try {
      const res = await fetch("/api/report/generate", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({}),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.stderr || "Report generation failed");
      showBanner("Daily HTML report generated.", "ok");
      await refreshAll();
    } catch (err) {
      showBanner(`Report failed: ${err.message}`, "err");
    } finally {
      setGeneratingReport(false);
    }
  };

  const latest = metrics.latest;
  const summary = metrics.summary || {};
  const samples = metrics.samples || [];

  const cpuWarn = config?.CPU_WARN_PCT ?? 85;
  const memWarn = config?.MEM_WARN_PCT ?? 85;
  const diskWarn = config?.DISK_WARN_PCT ?? 90;

  const net = latest?.network;
  const netOk = net
    ? net.ping_reachable > 0 && net.dns_status === "ok" && (net.operstate === "up" || net.iface === "lo")
    : true;

  return (
    <div className="app-shell">
      <header className="topbar">
        <div className="brand">
          <span className={`pulse-dot ${online ? "" : "offline"}`} aria-hidden="true" />
          <div>
            <h1>Autonix</h1>
            <p className="subtitle">
              {!online
                ? "Backend unreachable"
                : latest
                  ? `Host: ${latest.host} · Last sample: ${latest.timestamp}`
                  : "Connected · Waiting for first sample"}
            </p>
          </div>
        </div>

        <div className="toolbar">
          <label className="toggle-chip" title="Simulate healing actions without modifying system network state">
            <input type="checkbox" checked={dryRun} onChange={(e) => setDryRun(e.target.checked)} />
            <span>Dry-Run</span>
          </label>

          <select
            aria-label="Auto refresh interval"
            className="select-input"
            value={refreshMs}
            onChange={(e) => setRefreshMs(Number(e.target.value))}
          >
            <option value={10000}>Refresh: 10s</option>
            <option value={30000}>Refresh: 30s</option>
            <option value={0}>Refresh: Off</option>
          </select>

          <button type="button" className="btn btn-primary" disabled={runningCheck} onClick={handleRunCheck}>
            {runningCheck ? "Running..." : "Run Check Now"}
          </button>
          <button type="button" className="btn btn-secondary" disabled={generatingReport} onClick={handleGenerateReport}>
            {generatingReport ? "Generating..." : "Generate Report"}
          </button>
          <button type="button" className="btn btn-ghost" onClick={() => setConfigOpen(true)}>
            Edit Config
          </button>
          <button
            type="button"
            className="btn btn-ghost"
            onClick={() => setTheme((t) => (t === "light" ? "dark" : "light"))}
          >
            {theme === "light" ? "Dark" : "Light"}
          </button>
        </div>
      </header>

      {banner && (
        <div className={`banner ${banner.type}`} role="status" aria-live="polite">
          {banner.msg}
        </div>
      )}

      <main>
        <section className="kpi-grid" aria-label="Live system metrics">
          <article className="card">
            <div className="card-head">
              <span className="kpi-label">CPU Usage</span>
              <span className={`badge ${latest && latest.cpu.pct >= cpuWarn ? "badge-warn" : "badge-ok"}`}>
                {latest ? (latest.cpu.pct >= cpuWarn ? "HIGH" : "OK") : "--"}
              </span>
            </div>
            <div className="kpi-val">{latest ? `${latest.cpu.pct}%` : "--%"}</div>
            <div className="kpi-sub">
              {latest
                ? `Load: ${latest.cpu.load1} / ${latest.cpu.load5} / ${latest.cpu.load15} · Warn ≥ ${cpuWarn}%`
                : "Load: --"}
            </div>
            <div className="chart-wrap">
              <Sparkline values={samples.map((s) => s.cpu.pct)} color="#38bdf8" fixedMax={100} />
            </div>
          </article>

          <article className="card">
            <div className="card-head">
              <span className="kpi-label">Memory Usage</span>
              <span className={`badge ${latest && latest.memory.pct >= memWarn ? "badge-warn" : "badge-ok"}`}>
                {latest ? (latest.memory.pct >= memWarn ? "HIGH" : "OK") : "--"}
              </span>
            </div>
            <div className="kpi-val">{latest ? `${latest.memory.pct}%` : "--%"}</div>
            <div className="kpi-sub">
              {latest
                ? `${latest.memory.used_mb} / ${latest.memory.total_mb} MB · Warn ≥ ${memWarn}%`
                : "-- / -- MB"}
            </div>
            <div className="chart-wrap">
              <Sparkline values={samples.map((s) => s.memory.pct)} color="#a78bfa" fixedMax={100} />
            </div>
          </article>

          <article className="card">
            <div className="card-head">
              <span className="kpi-label">Disk (Max)</span>
              <span className={`badge ${latest && latest.disk.max_pct >= diskWarn ? "badge-warn" : "badge-ok"}`}>
                {latest ? (latest.disk.max_pct >= diskWarn ? "HIGH" : "OK") : "--"}
              </span>
            </div>
            <div className="kpi-val">{latest ? `${latest.disk.max_pct}%` : "--%"}</div>
            <div className="kpi-sub">
              {latest ? `${latest.disk.mounts.length} mountpoint(s) · Warn ≥ ${diskWarn}%` : "Mountpoints monitored"}
            </div>
            <div className="chart-wrap">
              <Sparkline values={samples.map((s) => s.disk.max_pct)} color="#f59e0b" fixedMax={100} />
            </div>
          </article>

          <article className="card">
            <div className="card-head">
              <span className="kpi-label">Network Health</span>
              <span className={`badge ${latest ? (netOk ? "badge-ok" : "badge-err") : "badge-ok"}`}>
                {latest ? (netOk ? "HEALTHY" : "DEGRADED") : "--"}
              </span>
            </div>
            <div className="kpi-val">
              {net ? (net.ping_rtt_ms < 0 ? "Timeout" : `${net.ping_rtt_ms} ms`) : "-- ms"}
            </div>
            <div className="kpi-sub">
              {net ? `Loss: ${net.ping_loss_pct}% · DNS: ${net.dns_status} · ${net.iface}` : "Loss: --% · DNS: --"}
            </div>
            <div className="chart-wrap">
              <Sparkline values={samples.map((s) => s.network.ping_rtt_ms)} color="#22c55e" fixedMax={0} />
            </div>
          </article>
        </section>

        <section className="split-grid">
          <article className="card">
            <div className="section-head">
              <h2>Network &amp; Disk Details</h2>
              <span className="muted">
                {summary.sample_count || 0} samples ({summary.date || "today"})
              </span>
            </div>

            {net && (
              <div className="net-stats">
                <div className="mini-stat">
                  <div className="label">Interface</div>
                  <div className="val">{net.iface} ({net.operstate})</div>
                </div>
                <div className="mini-stat">
                  <div className="label">DNS Check</div>
                  <div className="val">{net.dns_status.toUpperCase()}</div>
                </div>
                <div className="mini-stat">
                  <div className="label">Active Sockets</div>
                  <div className="val">{net.active_sockets}</div>
                </div>
                <div className="mini-stat">
                  <div className="label">RX / TX</div>
                  <div className="val">{formatBytes(net.rx_bytes)} / {formatBytes(net.tx_bytes)}</div>
                </div>
                <div className="mini-stat">
                  <div className="label">Alerts Today</div>
                  <div className="val">{summary.alerts_total ?? 0}</div>
                </div>
                <div className="mini-stat">
                  <div className="label">Heals Today</div>
                  <div className="val">{summary.heals_total ?? 0}</div>
                </div>
              </div>
            )}

            <h3 className="sub-heading">Disk Mountpoints</h3>
            <div className="table-wrap">
              <table>
                <thead>
                  <tr><th>Mount</th><th>Size</th><th>Used</th><th>Avail</th><th>Usage</th></tr>
                </thead>
                <tbody>
                  {latest?.disk?.mounts?.length ? (
                    latest.disk.mounts.map((m) => (
                      <tr key={m.mount}>
                        <td><code>{m.mount}</code></td>
                        <td>{m.size_mb} MB</td>
                        <td>{m.used_mb} MB</td>
                        <td>{m.avail_mb} MB</td>
                        <td>
                          <span className={`badge ${m.pct >= diskWarn ? "badge-err" : m.pct >= 75 ? "badge-warn" : "badge-ok"}`}>
                            {m.pct}%
                          </span>
                        </td>
                      </tr>
                    ))
                  ) : (
                    <tr><td colSpan={5} className="muted">No mountpoint data yet.</td></tr>
                  )}
                </tbody>
              </table>
            </div>
          </article>

          <article className="card">
            <div className="section-head">
              <h2>Daily HTML Reports</h2>
              <a href="/reports/latest.html" target="_blank" rel="noopener noreferrer" className="link">
                Open Latest &rarr;
              </a>
            </div>
            <div className="table-wrap">
              <table>
                <thead>
                  <tr><th>Report</th><th>Size</th><th>Updated</th><th>Action</th></tr>
                </thead>
                <tbody>
                  {reports.length ? (
                    reports.map((r) => (
                      <tr key={r.name}>
                        <td>{r.name}</td>
                        <td>{formatBytes(r.size_bytes)}</td>
                        <td>{r.modified.replace("T", " ")}</td>
                        <td>
                          <a href={r.url} target="_blank" rel="noopener noreferrer" className="link">
                            View
                          </a>
                        </td>
                      </tr>
                    ))
                  ) : (
                    <tr><td colSpan={4} className="muted">No HTML reports generated yet.</td></tr>
                  )}
                </tbody>
              </table>
            </div>
          </article>
        </section>

        <section className="card">
          <div className="section-head">
            <h2>Activity &amp; Self-Healing Logs</h2>
            <div className="tab-group" role="tablist">
              <button
                type="button"
                className={`tab-btn ${activeLog === "autonix" ? "active" : ""}`}
                onClick={() => setActiveLog("autonix")}
              >
                Autonix &amp; Healing
              </button>
              <button
                type="button"
                className={`tab-btn ${activeLog === "alerts" ? "active" : ""}`}
                onClick={() => setActiveLog("alerts")}
              >
                Alerts
              </button>
            </div>
          </div>
          <ul className="log-feed">
            {logs.length ? (
              logs.map((line, i) => <li key={i}>{line}</li>)
            ) : (
              <li className="muted">No {activeLog} log entries yet.</li>
            )}
          </ul>
        </section>
      </main>

      <ConfigModal
        open={configOpen}
        config={config}
        onClose={() => setConfigOpen(false)}
        onSaved={(newCfg) => {
          setConfig(newCfg);
          setConfigOpen(false);
          showBanner("Configuration saved to autonix.conf.", "ok");
        }}
      />
    </div>
  );
}
