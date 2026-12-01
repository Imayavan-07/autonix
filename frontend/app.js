(() => {
  "use strict";

  const state = {
    activeLog: "autonix",
    timerId: null,
  };

  const els = {
    connDot: document.getElementById("conn-dot"),
    hostMeta: document.getElementById("host-meta"),
    dryRun: document.getElementById("dry-run-toggle"),
    refreshSelect: document.getElementById("refresh-select"),
    btnRunCheck: document.getElementById("btn-run-check"),
    btnGenReport: document.getElementById("btn-gen-report"),
    btnOpenConfig: document.getElementById("btn-open-config"),
    btnCloseConfig: document.getElementById("btn-close-config"),
    btnTheme: document.getElementById("btn-theme"),
    banner: document.getElementById("status-banner"),
    cpuVal: document.getElementById("cpu-val"),
    cpuSub: document.getElementById("cpu-sub"),
    cpuBadge: document.getElementById("cpu-badge"),
    cpuChart: document.getElementById("cpu-chart"),
    memVal: document.getElementById("mem-val"),
    memSub: document.getElementById("mem-sub"),
    memBadge: document.getElementById("mem-badge"),
    memChart: document.getElementById("mem-chart"),
    diskVal: document.getElementById("disk-val"),
    diskSub: document.getElementById("disk-sub"),
    diskBadge: document.getElementById("disk-badge"),
    diskChart: document.getElementById("disk-chart"),
    netVal: document.getElementById("net-val"),
    netSub: document.getElementById("net-sub"),
    netBadge: document.getElementById("net-badge"),
    netChart: document.getElementById("net-chart"),
    sampleMeta: document.getElementById("sample-meta"),
    netDetails: document.getElementById("net-details"),
    mountsTbody: document.getElementById("mounts-tbody"),
    reportsTbody: document.getElementById("reports-tbody"),
    logFeed: document.getElementById("log-feed"),
    configDialog: document.getElementById("config-dialog"),
    configTbody: document.getElementById("config-tbody"),
  };

  function showBanner(msg, type = "ok") {
    els.banner.textContent = msg;
    els.banner.className = `banner ${type}`;
    setTimeout(() => {
      els.banner.classList.add("hidden");
    }, 5000);
  }

  function renderSparkline(container, values, color, fixedMax = 0) {
    container.textContent = "";
    const ns = "http://www.w3.org/2000/svg";
    const w = 320;
    const h = 64;
    const pad = 4;

    const svg = document.createElementNS(ns, "svg");
    svg.setAttribute("viewBox", `0 0 ${w} ${h}`);
    svg.setAttribute("preserveAspectRatio", "none");

    if (!values.length) {
      const txt = document.createElementNS(ns, "text");
      txt.setAttribute("x", "8");
      txt.setAttribute("y", "36");
      txt.setAttribute("fill", "#8b9bb4");
      txt.setAttribute("font-size", "12");
      txt.textContent = "No samples yet";
      svg.appendChild(txt);
      container.appendChild(svg);
      return;
    }

    const clean = values.map((v) => (v < 0 ? 0 : v));
    const maxv = fixedMax > 0 ? fixedMax : Math.max(1, ...clean);
    const uw = w - pad * 2;
    const uh = h - pad * 2;

    const pts = clean.map((v, i) => {
      const x = clean.length === 1 ? w / 2 : pad + (i * uw) / (clean.length - 1);
      const y = pad + uh - (v / maxv) * uh;
      return `${x.toFixed(1)},${y.toFixed(1)}`;
    });

    const linePts = clean.length === 1
      ? `${pad},${pts[0].split(",")[1]} ${w - pad},${pts[0].split(",")[1]}`
      : pts.join(" ");

    const area = document.createElementNS(ns, "polygon");
    area.setAttribute("points", `${pad},${h - pad} ${linePts} ${w - pad},${h - pad}`);
    area.setAttribute("fill", color);
    area.setAttribute("fill-opacity", "0.16");

    const poly = document.createElementNS(ns, "polyline");
    poly.setAttribute("points", linePts);
    poly.setAttribute("fill", "none");
    poly.setAttribute("stroke", color);
    poly.setAttribute("stroke-width", "2.2");
    poly.setAttribute("stroke-linecap", "round");
    poly.setAttribute("stroke-linejoin", "round");

    svg.appendChild(area);
    svg.appendChild(poly);
    container.appendChild(svg);
  }

  function setBadge(el, label, level) {
    el.textContent = label;
    el.className = `badge badge-${level}`;
  }

  function formatBytes(bytes) {
    if (!Number.isFinite(bytes) || bytes <= 0) return "0 B";
    const units = ["B", "KB", "MB", "GB", "TB"];
    const idx = Math.min(Math.floor(Math.log(bytes) / Math.log(1024)), units.length - 1);
    return `${(bytes / 1024 ** idx).toFixed(1)} ${units[idx]}`;
  }

  function renderMetrics(data) {
    const { summary, latest, samples } = data;
    els.sampleMeta.textContent = `${summary.sample_count} samples (${summary.date})`;

    if (!latest) {
      els.hostMeta.textContent = "Connected · Waiting for first sample";
      return;
    }

    els.hostMeta.textContent = `Host: ${latest.host} · Last sample: ${latest.timestamp}`;

    // CPU
    const cpu = latest.cpu.pct;
    els.cpuVal.textContent = `${cpu}%`;
    els.cpuSub.textContent = `Load: ${latest.cpu.load1} / ${latest.cpu.load5} / ${latest.cpu.load15} · Avg: ${summary.avg_cpu_pct}%`;
    setBadge(els.cpuBadge, cpu >= 85 ? "HIGH" : "OK", cpu >= 85 ? "warn" : "ok");
    renderSparkline(els.cpuChart, samples.map((s) => s.cpu.pct), "#38bdf8", 100);

    // Memory
    const mem = latest.memory.pct;
    els.memVal.textContent = `${mem}%`;
    els.memSub.textContent = `${latest.memory.used_mb} / ${latest.memory.total_mb} MB · Swap: ${latest.memory.swap_pct}%`;
    setBadge(els.memBadge, mem >= 85 ? "HIGH" : "OK", mem >= 85 ? "warn" : "ok");
    renderSparkline(els.memChart, samples.map((s) => s.memory.pct), "#a78bfa", 100);

    // Disk
    const disk = latest.disk.max_pct;
    els.diskVal.textContent = `${disk}%`;
    els.diskSub.textContent = `${latest.disk.mounts.length} mountpoint(s) monitored`;
    setBadge(els.diskBadge, disk >= 90 ? "HIGH" : "OK", disk >= 90 ? "warn" : "ok");
    renderSparkline(els.diskChart, samples.map((s) => s.disk.max_pct), "#f59e0b", 100);

    // Network
    const net = latest.network;
    const netOk = net.ping_reachable > 0 && net.dns_status === "ok" && (net.operstate === "up" || net.iface === "lo");
    els.netVal.textContent = net.ping_rtt_ms < 0 ? "Timeout" : `${net.ping_rtt_ms} ms`;
    els.netSub.textContent = `Loss: ${net.ping_loss_pct}% · DNS: ${net.dns_status} · ${net.iface}`;
    setBadge(els.netBadge, netOk ? "HEALTHY" : "DEGRADED", netOk ? "ok" : "err");
    renderSparkline(els.netChart, samples.map((s) => s.network.ping_rtt_ms), "#22c55e", 0);

    // Network detail tiles
    const stats = [
      ["Interface", `${net.iface} (${net.operstate})`],
      ["DNS Check", net.dns_status.toUpperCase()],
      ["Active Sockets", String(net.active_sockets)],
      ["RX / TX", `${formatBytes(net.rx_bytes)} / ${formatBytes(net.tx_bytes)}`],
      ["Alerts Today", String(summary.alerts_total)],
      ["Heals Today", String(summary.heals_total)],
    ];
    els.netDetails.textContent = "";
    for (const [label, val] of stats) {
      const box = document.createElement("div");
      box.className = "mini-stat";
      const lEl = document.createElement("div");
      lEl.className = "label";
      lEl.textContent = label;
      const vEl = document.createElement("div");
      vEl.className = "val";
      vEl.textContent = val;
      box.append(lEl, vEl);
      els.netDetails.appendChild(box);
    }

    // Mountpoints table
    els.mountsTbody.textContent = "";
    for (const m of latest.disk.mounts || []) {
      const tr = document.createElement("tr");
      const badgeCls = m.pct >= 90 ? "badge-err" : m.pct >= 75 ? "badge-warn" : "badge-ok";
      const cells = [m.mount, `${m.size_mb} MB`, `${m.used_mb} MB`, `${m.avail_mb} MB`];
      for (const c of cells) {
        const td = document.createElement("td");
        td.textContent = c;
        tr.appendChild(td);
      }
      const tdPct = document.createElement("td");
      const sp = document.createElement("span");
      sp.className = `badge ${badgeCls}`;
      sp.textContent = `${m.pct}%`;
      tdPct.appendChild(sp);
      tr.appendChild(tdPct);
      els.mountsTbody.appendChild(tr);
    }
  }

  function renderReports(data) {
    els.reportsTbody.textContent = "";
    if (!data.reports.length) {
      const tr = document.createElement("tr");
      const td = document.createElement("td");
      td.colSpan = 4;
      td.className = "muted";
      td.textContent = "No HTML reports generated yet.";
      tr.appendChild(td);
      els.reportsTbody.appendChild(tr);
      return;
    }

    for (const r of data.reports) {
      const tr = document.createElement("tr");
      const tdName = document.createElement("td");
      tdName.textContent = r.name;
      const tdSize = document.createElement("td");
      tdSize.textContent = formatBytes(r.size_bytes);
      const tdMod = document.createElement("td");
      tdMod.textContent = r.modified.replace("T", " ");
      const tdAct = document.createElement("td");
      const a = document.createElement("a");
      a.href = r.url;
      a.target = "_blank";
      a.rel = "noopener";
      a.className = "link";
      a.textContent = "View";
      tdAct.appendChild(a);
      tr.append(tdName, tdSize, tdMod, tdAct);
      els.reportsTbody.appendChild(tr);
    }
  }

  function renderLogs(data) {
    els.logFeed.textContent = "";
    if (!data.lines.length) {
      const li = document.createElement("li");
      li.className = "muted";
      li.textContent = `No ${data.type} log entries yet.`;
      els.logFeed.appendChild(li);
      return;
    }
    for (const line of data.lines) {
      const li = document.createElement("li");
      li.textContent = line;
      els.logFeed.appendChild(li);
    }
  }

  async function refreshAll() {
    try {
      const [mRes, rRes, lRes] = await Promise.all([
        fetch("/api/metrics"),
        fetch("/api/reports"),
        fetch(`/api/logs?type=${encodeURIComponent(state.activeLog)}&limit=80`),
      ]);
      if (!mRes.ok || !rRes.ok || !lRes.ok) throw new Error("API error");

      const [metrics, reports, logs] = await Promise.all([mRes.json(), rRes.json(), lRes.json()]);
      els.connDot.classList.remove("offline");
      renderMetrics(metrics);
      renderReports(reports);
      renderLogs(logs);
    } catch {
      els.connDot.classList.add("offline");
      els.hostMeta.textContent = "Backend unreachable";
    }
  }

  function setupAutoRefresh() {
    if (state.timerId) clearInterval(state.timerId);
    const ms = Number(els.refreshSelect.value);
    if (ms > 0) {
      state.timerId = setInterval(refreshAll, ms);
    }
  }

  els.btnRunCheck.addEventListener("click", async () => {
    els.btnRunCheck.disabled = true;
    els.btnRunCheck.textContent = "Running...";
    try {
      const res = await fetch("/api/monitor/run", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ dry_run: els.dryRun.checked }),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.stderr || "Check failed");
      showBanner("Health check completed and recorded.", "ok");
      await refreshAll();
    } catch (err) {
      showBanner(`Check failed: ${err.message}`, "err");
    } finally {
      els.btnRunCheck.disabled = false;
      els.btnRunCheck.textContent = "Run Check Now";
    }
  });

  els.btnGenReport.addEventListener("click", async () => {
    els.btnGenReport.disabled = true;
    els.btnGenReport.textContent = "Generating...";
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
      els.btnGenReport.disabled = false;
      els.btnGenReport.textContent = "Generate Report";
    }
  });

  els.refreshSelect.addEventListener("change", setupAutoRefresh);

  document.querySelectorAll(".tab-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".tab-btn").forEach((b) => {
        b.classList.remove("active");
        b.setAttribute("aria-selected", "false");
      });
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      state.activeLog = btn.dataset.log;
      refreshAll();
    });
  });

  els.btnOpenConfig.addEventListener("click", async () => {
    try {
      const res = await fetch("/api/config");
      const data = await res.json();
      els.configTbody.textContent = "";
      for (const [k, v] of Object.entries(data.config || {})) {
        const tr = document.createElement("tr");
        const tdK = document.createElement("td");
        tdK.textContent = k;
        const tdV = document.createElement("td");
        tdV.textContent = v || "(empty)";
        tr.append(tdK, tdV);
        els.configTbody.appendChild(tr);
      }
      els.configDialog.showModal();
    } catch {
      showBanner("Unable to load configuration.", "err");
    }
  });

  els.btnCloseConfig.addEventListener("click", () => els.configDialog.close());
  els.configDialog.addEventListener("click", (e) => {
    if (e.target === els.configDialog) els.configDialog.close();
  });

  // Theme persistence
  const savedTheme = localStorage.getItem("autonix-theme");
  if (savedTheme) document.documentElement.setAttribute("data-theme", savedTheme);

  els.btnTheme.addEventListener("click", () => {
    const cur = document.documentElement.getAttribute("data-theme");
    const next = cur === "light" ? "dark" : "light";
    document.documentElement.setAttribute("data-theme", next);
    localStorage.setItem("autonix-theme", next);
  });

  setupAutoRefresh();
  refreshAll();
})();
