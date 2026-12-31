// metrics.js — Shared decentralization metric computation
//  Four indices based on Fu et al. (2024)
//  Fu et al. 2024 Commonly used decentralization metrics (Shannon, Gini, HHI, Nakamoto)
//  adapted from literature on blockchain decentralization analysis
//   Shannon Entropi  H = -Σ p_i * ln(p_i)          higher = more decentralized
//   Gini Katsayısı   G = Σ|x_i - x_j| / (2n²x̄)      lower = more even
//   Nakamoto Katsayısı N = min{k : cumulative share > %50} higher = more decentralized
//   HHI              HHI = Σ p_i²                       lower = more concentrated
//
// All measures computed as a multidimensional decentralization vector
// Each captures a different aspect.
//delegate/voter/miner. All equal across models except selection

/** Normalize to shares p_i summing to 1. */
function toShares(counts) {
  const total = counts.reduce((a, b) => a + b, 0);
  if (total === 0) return counts.map(() => 0);
  return counts.map((c) => c / total);
}

/** Shannon entropy, 0-share entries handled (lim p->0 of p ln p = 0). */
function shannonEntropy(counts) {
  const p = toShares(counts);
  let h = 0;
  for (const pi of p) {
    if (pi > 0) h -= pi * Math.log(pi);
  }
  return h;
}

/** Normalized Shannon [0,1]: H / ln(n), comparable across participant counts. */
function normalizedShannon(counts) {
  const n = counts.length;
  if (n <= 1) return 0;
  return shannonEntropy(counts) / Math.log(n);
}

/** Gini coefficient via mean absolute difference. */

function giniCoefficient(counts) {
  const n = counts.length;
  if (n === 0) return 0;
  const mean = counts.reduce((a, b) => a + b, 0) / n;
  if (mean === 0) return 0;
  let sumAbsDiff = 0;
  for (let i = 0; i < n; i++) {
    for (let j = 0; j < n; j++) {
      sumAbsDiff += Math.abs(counts[i] - counts[j]);
    }
  }
  return sumAbsDiff / (2 * n * n * mean);
}

/**  Nakamoto coefficient: min entities whose cumulative share exceeds 50%. */
function nakamotoCoefficient(counts) {
  const shares = toShares(counts).slice().sort((a, b) => b - a);
  let cum = 0;
  for (let k = 0; k < shares.length; k++) {
    cum += shares[k];
    if (cum > 0.5) return k + 1;
  }
  return shares.length;
}

/** Herfindahl-Hirschman Index: Σ p_i². */
function hhi(counts) {
  const p = toShares(counts);
  return p.reduce((acc, pi) => acc + pi * pi, 0);
}

/** Compute all metrics at once. */
function computeAll(counts) {
  return {
    n: counts.length,
    totalBlocks: counts.reduce((a, b) => a + b, 0),
    shannon: shannonEntropy(counts),
    shannonNorm: normalizedShannon(counts),
    gini: giniCoefficient(counts),
    nakamoto: nakamotoCoefficient(counts),
    hhi: hhi(counts),
  };
}

module.exports = {
  toShares,
  shannonEntropy,
  normalizedShannon,
  giniCoefficient,
  nakamotoCoefficient,
  hhi,
  computeAll,
};
