// export.js — Result exporters (no external dependencies)
// Produces two artefacts the thesis can use directly:
//   1. writeCSV  -> results.csv  (open in Excel; build tables/charts there)
//   2. writeSVG  -> results.svg  (vector bar chart; paste straight into Word,
//                                 scales without quality loss, no libraries)
// Pure JS string building — works on any machine with Node, nothing to install.

const fs = require("fs");

/**
 * Write a CSV of the mean metrics per model.
 * @param {string} path           output file path
 * @param {Array}  rows           [{ model, shannon, gini, nakamoto, hhi, ... }]
 */
function writeCSV(path, rows) {
  const header = [
    "Model",
    "Shannon",
    "NormalizedShannon",
    "Gini",
    "Nakamoto",
    "HHI",
    "Gini_SD",
    "Nakamoto_SD",
  ].join(",");

  const lines = rows.map((r) =>
    [
      '"' + r.model + '"',
      r.shannon.toFixed(4),
      r.shannonNorm.toFixed(4),
      r.gini.toFixed(4),
      r.nakamoto.toFixed(2),
      r.hhi.toFixed(4),
      r.giniSd.toFixed(4),
      r.nakamotoSd.toFixed(2),
    ].join(",")
  );

  fs.writeFileSync(path, header + "\n" + lines.join("\n") + "\n");
}

/**
 * Write an SVG grouped bar chart of the four metrics across the three models.
 * Each metric is normalized to [0,1] within its own group so bars are
 * visually comparable (raw values are still printed as labels).
 */
function writeSVG(path, rows) {
  const metrics = [
    { key: "shannon", label: "Shannon", higherBetter: true },
    { key: "gini", label: "Gini", higherBetter: false },
    { key: "nakamoto", label: "Nakamoto", higherBetter: true },
    { key: "hhi", label: "HHI", higherBetter: false },
  ];

  const colors = ["#2563eb", "#f59e0b", "#dc2626"]; // model colors
  const W = 820, H = 460;
  const padL = 60, padR = 20, padT = 60, padB = 90;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;

  const groupCount = metrics.length;
  const barsPerGroup = rows.length;
  const groupGap = 40;
  const groupW = (plotW - groupGap * (groupCount - 1)) / groupCount;
  const barGap = 6;
  const barW = (groupW - barGap * (barsPerGroup - 1)) / barsPerGroup;

  let svg = "";
  svg += `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}" font-family="Arial, sans-serif">`;
  svg += `<rect width="${W}" height="${H}" fill="white"/>`;
  svg += `<text x="${W / 2}" y="30" text-anchor="middle" font-size="18" font-weight="bold">Decentralization Metrics by Consensus Model (mean of trials)</text>`;

  // y axis baseline
  const baseY = padT + plotH;
  svg += `<line x1="${padL}" y1="${baseY}" x2="${W - padR}" y2="${baseY}" stroke="#333" stroke-width="1.5"/>`;
  svg += `<line x1="${padL}" y1="${padT}" x2="${padL}" y2="${baseY}" stroke="#333" stroke-width="1.5"/>`;

  // For each metric group, normalize the three model values to [0,1] for bar height
  metrics.forEach((metric, gi) => {
    const vals = rows.map((r) => r[metric.key]);
    const maxV = Math.max(...vals, 1e-9);
    const groupX = padL + gi * (groupW + groupGap);

    // group label
    svg += `<text x="${groupX + groupW / 2}" y="${baseY + 20}" text-anchor="middle" font-size="13" font-weight="bold">${metric.label}</text>`;
    svg += `<text x="${groupX + groupW / 2}" y="${baseY + 36}" text-anchor="middle" font-size="10" fill="#666">${metric.higherBetter ? "(higher = better)" : "(lower = better)"}</text>`;

    rows.forEach((r, bi) => {
      const v = r[metric.key];
      const norm = maxV === 0 ? 0 : v / maxV;
      const barH = norm * plotH * 0.92;
      const x = groupX + bi * (barW + barGap);
      const y = baseY - barH;
      svg += `<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${barW.toFixed(1)}" height="${barH.toFixed(1)}" fill="${colors[bi]}" rx="2"/>`;
      // value label above bar
      const valTxt = metric.key === "nakamoto" ? v.toFixed(1) : v.toFixed(3);
      svg += `<text x="${(x + barW / 2).toFixed(1)}" y="${(y - 5).toFixed(1)}" text-anchor="middle" font-size="9" fill="#222">${valTxt}</text>`;
    });
  });

  // legend
  const legendY = padT - 25;
  let lx = padL;
  rows.forEach((r, bi) => {
    svg += `<rect x="${lx}" y="${legendY}" width="14" height="14" fill="${colors[bi]}" rx="2"/>`;
    svg += `<text x="${lx + 19}" y="${legendY + 12}" font-size="11">${r.model.trim()}</text>`;
    lx += 19 + r.model.trim().length * 6.2 + 24;
  });

  svg += `</svg>`;
  fs.writeFileSync(path, svg);
}

/**
 * Write a CSV with a Scale column, for multiple participant counts stacked.
 * @param {string} path  output path
 * @param {Array}  rows  [{ scale, model, shannon, shannonNorm, gini, nakamoto, hhi, giniSd, nakamotoSd }]
 */
function writeMultiScaleCSV(path, rows) {
  const header = [
    "Scale",
    "Model",
    "Shannon",
    "NormalizedShannon",
    "Gini",
    "Nakamoto",
    "HHI",
    "Gini_SD",
    "Nakamoto_SD",
  ].join(",");

  const lines = rows.map((r) =>
    [
      r.scale,
      '"' + r.model + '"',
      r.shannon.toFixed(4),
      r.shannonNorm.toFixed(4),
      r.gini.toFixed(4),
      r.nakamoto.toFixed(2),
      r.hhi.toFixed(4),
      r.giniSd.toFixed(4),
      r.nakamotoSd.toFixed(2),
    ].join(",")
  );

  fs.writeFileSync(path, header + "\n" + lines.join("\n") + "\n");
}

module.exports = { writeCSV, writeSVG, writeMultiScaleCSV };
