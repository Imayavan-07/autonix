import React from "react";

export default function Sparkline({ values = [], color = "#38bdf8", fixedMax = 0 }) {
  const w = 320;
  const h = 64;
  const pad = 4;

  if (!values.length) {
    return (
      <svg viewBox={`0 0 ${w} ${h}`} preserveAspectRatio="none" aria-label="Empty trend chart">
        <text x="8" y="36" fill="#8b9bb4" fontSize="12">
          No samples yet
        </text>
      </svg>
    );
  }

  const clean = values.map((v) => (v < 0 ? 0 : Number(v) || 0));
  const maxv = fixedMax > 0 ? fixedMax : Math.max(1, ...clean);
  const uw = w - pad * 2;
  const uh = h - pad * 2;

  const pts = clean.map((v, i) => {
    const x = clean.length === 1 ? w / 2 : pad + (i * uw) / (clean.length - 1);
    const y = pad + uh - (v / maxv) * uh;
    return `${x.toFixed(1)},${y.toFixed(1)}`;
  });

  const linePts =
    clean.length === 1
      ? `${pad},${pts[0].split(",")[1]} ${w - pad},${pts[0].split(",")[1]}`
      : pts.join(" ");

  const areaPts = `${pad},${h - pad} ${linePts} ${w - pad},${h - pad}`;

  return (
    <svg viewBox={`0 0 ${w} ${h}`} preserveAspectRatio="none">
      <polygon points={areaPts} fill={color} fillOpacity="0.16" />
      <polyline
        points={linePts}
        fill="none"
        stroke={color}
        strokeWidth="2.2"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </svg>
  );
}
