import React, { useEffect, useState } from "react";

export default function ConfigModal({ open, config, onClose, onSaved }) {
  const [form, setForm] = useState(null);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    if (open && config) {
      setForm({
        ...config,
        DISK_MOUNTPOINTS: Array.isArray(config.DISK_MOUNTPOINTS)
          ? config.DISK_MOUNTPOINTS.join(", ")
          : String(config.DISK_MOUNTPOINTS || "/"),
        PING_TARGETS: Array.isArray(config.PING_TARGETS)
          ? config.PING_TARGETS.join(", ")
          : String(config.PING_TARGETS || "1.1.1.1, 8.8.8.8"),
      });
      setError("");
    }
  }, [open, config]);

  if (!open || !form) return null;

  const updateField = (key, val) => {
    setForm((prev) => ({ ...prev, [key]: val }));
  };

  const handleSubmit = async (e) => {
    e.preventDefault();
    setSaving(true);
    setError("");
    try {
      const payload = {
        ...form,
        CPU_WARN_PCT: Number(form.CPU_WARN_PCT),
        MEM_WARN_PCT: Number(form.MEM_WARN_PCT),
        DISK_WARN_PCT: Number(form.DISK_WARN_PCT),
        DISK_MOUNTPOINTS: form.DISK_MOUNTPOINTS.split(",").map((s) => s.trim()).filter(Boolean),
        PING_TARGETS: form.PING_TARGETS.split(",").map((s) => s.trim()).filter(Boolean),
        PING_COUNT: Number(form.PING_COUNT),
        PING_TIMEOUT_SEC: Number(form.PING_TIMEOUT_SEC),
        PING_LOSS_WARN_PCT: Number(form.PING_LOSS_WARN_PCT),
        PING_LATENCY_WARN_MS: Number(form.PING_LATENCY_WARN_MS),
        HEAL_COOLDOWN_SEC: Number(form.HEAL_COOLDOWN_SEC),
        HEAL_MAX_RETRIES: Number(form.HEAL_MAX_RETRIES),
        REPORT_RETENTION_DAYS: Number(form.REPORT_RETENTION_DAYS),
      };

      const res = await fetch("/api/config", {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ config: payload }),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) {
        throw new Error(data.error || "Failed to save configuration.");
      }
      onSaved(data.config);
    } catch (err) {
      setError(err.message);
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="modal-backdrop" role="dialog" aria-modal="true" aria-labelledby="cfg-title" onClick={onClose}>
      <div className="modal-panel" onClick={(e) => e.stopPropagation()}>
        <div className="dialog-head">
          <h2 id="cfg-title">Configuration Editor (autonix.conf)</h2>
          <button type="button" className="btn btn-ghost" onClick={onClose} aria-label="Close">
            &times;
          </button>
        </div>

        <form onSubmit={handleSubmit} className="dialog-body config-form">
          {error && <div className="banner err">{error}</div>}

          <fieldset className="cfg-group">
            <legend>Resource Thresholds (Alert-Only)</legend>
            <div className="cfg-grid">
              <label>
                <span>CPU Warn (%)</span>
                <input type="number" min="1" max="100" value={form.CPU_WARN_PCT} onChange={(e) => updateField("CPU_WARN_PCT", e.target.value)} required />
              </label>
              <label>
                <span>Memory Warn (%)</span>
                <input type="number" min="1" max="100" value={form.MEM_WARN_PCT} onChange={(e) => updateField("MEM_WARN_PCT", e.target.value)} required />
              </label>
              <label>
                <span>Disk Warn (%)</span>
                <input type="number" min="1" max="100" value={form.DISK_WARN_PCT} onChange={(e) => updateField("DISK_WARN_PCT", e.target.value)} required />
              </label>
              <label className="span-2">
                <span>Disk Mountpoints (comma-separated)</span>
                <input type="text" value={form.DISK_MOUNTPOINTS} onChange={(e) => updateField("DISK_MOUNTPOINTS", e.target.value)} required />
              </label>
            </div>
          </fieldset>

          <fieldset className="cfg-group">
            <legend>Network Monitoring</legend>
            <div className="cfg-grid">
              <label>
                <span>Interface (&quot;auto&quot; or name)</span>
                <input type="text" value={form.NET_INTERFACE} onChange={(e) => updateField("NET_INTERFACE", e.target.value)} required />
              </label>
              <label>
                <span>DNS Test Domain</span>
                <input type="text" value={form.DNS_TEST_DOMAIN} onChange={(e) => updateField("DNS_TEST_DOMAIN", e.target.value)} required />
              </label>
              <label className="span-2">
                <span>Ping Targets (comma-separated)</span>
                <input type="text" value={form.PING_TARGETS} onChange={(e) => updateField("PING_TARGETS", e.target.value)} required />
              </label>
              <label>
                <span>Ping Count</span>
                <input type="number" min="1" max="20" value={form.PING_COUNT} onChange={(e) => updateField("PING_COUNT", e.target.value)} required />
              </label>
              <label>
                <span>Ping Timeout (sec)</span>
                <input type="number" min="1" max="30" value={form.PING_TIMEOUT_SEC} onChange={(e) => updateField("PING_TIMEOUT_SEC", e.target.value)} required />
              </label>
              <label>
                <span>Packet Loss Warn (%)</span>
                <input type="number" min="0" max="100" value={form.PING_LOSS_WARN_PCT} onChange={(e) => updateField("PING_LOSS_WARN_PCT", e.target.value)} required />
              </label>
              <label>
                <span>Latency Warn (ms)</span>
                <input type="number" min="1" max="10000" value={form.PING_LATENCY_WARN_MS} onChange={(e) => updateField("PING_LATENCY_WARN_MS", e.target.value)} required />
              </label>
            </div>
          </fieldset>

          <fieldset className="cfg-group">
            <legend>Network Self-Healing</legend>
            <div className="cfg-grid">
              <label className="checkbox-row">
                <input type="checkbox" checked={Boolean(form.HEAL_ENABLED)} onChange={(e) => updateField("HEAL_ENABLED", e.target.checked)} />
                <span>Enable Network Self-Healing</span>
              </label>
              <label>
                <span>Heal Cooldown (sec)</span>
                <input type="number" min="0" max="86400" value={form.HEAL_COOLDOWN_SEC} onChange={(e) => updateField("HEAL_COOLDOWN_SEC", e.target.value)} required />
              </label>
              <label>
                <span>Max Retries</span>
                <input type="number" min="1" max="10" value={form.HEAL_MAX_RETRIES} onChange={(e) => updateField("HEAL_MAX_RETRIES", e.target.value)} required />
              </label>
            </div>
          </fieldset>

          <fieldset className="cfg-group">
            <legend>Alerting &amp; Reports</legend>
            <div className="cfg-grid">
              <label className="checkbox-row">
                <input type="checkbox" checked={Boolean(form.NOTIFY_DESKTOP)} onChange={(e) => updateField("NOTIFY_DESKTOP", e.target.checked)} />
                <span>Desktop Notifications (notify-send)</span>
              </label>
              <label>
                <span>Report Retention (days)</span>
                <input type="number" min="1" max="3650" value={form.REPORT_RETENTION_DAYS} onChange={(e) => updateField("REPORT_RETENTION_DAYS", e.target.value)} required />
              </label>
              <label className="span-2">
                <span>Webhook URL (optional)</span>
                <input type="url" placeholder="https://example.com/webhook" value={form.WEBHOOK_URL} onChange={(e) => updateField("WEBHOOK_URL", e.target.value)} />
              </label>
            </div>
          </fieldset>

          <div className="dialog-actions">
            <button type="button" className="btn btn-secondary" onClick={onClose}>
              Cancel
            </button>
            <button type="submit" className="btn btn-primary" disabled={saving}>
              {saving ? "Saving..." : "Save Configuration"}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
