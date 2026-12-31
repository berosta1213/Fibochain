const { ethers } = require("hardhat");
const fs = require("fs");
const path = require("path");

const PARTICIPANTS = Number(process.env.BENCH_PARTICIPANTS || 4);
const REPEATS = Number(process.env.BENCH_REPEATS || 5);
const FUND_PER_WALLET_ETH = process.env.FUND_PER_WALLET_ETH || "0.01";
const PBFT_THRESHOLD_BPS = 6667n;
const BPS_DENOMINATOR = 10000n;

function ensureDir(p) { fs.mkdirSync(p, { recursive: true }); }
function nowIso() { return new Date().toISOString(); }
function csvSafe(v) {
  const s = String(v ?? "");
  return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}
function mean(xs) { return xs.length ? xs.reduce((a,b)=>a+b,0) / xs.length : 0; }
function sd(xs) {
  if (!xs.length) return 0;
  const m = mean(xs);
  return Math.sqrt(mean(xs.map(x => (x-m) ** 2)));
}

async function txMetrics(txPromise, phase, model, mode, trial) {
  const started = Date.now();
  const tx = await txPromise;
  const receipt = await tx.wait();
  const ended = Date.now();
  const gasPrice = receipt.gasPrice ?? tx.gasPrice ?? 0n;
  const costWei = receipt.gasUsed * gasPrice;
  return {
    timestamp: nowIso(), model, mode, trial, phase,
    txHash: receipt.hash,
    blockNumber: receipt.blockNumber,
    gasUsed: Number(receipt.gasUsed),
    gasPriceWei: gasPrice.toString(),
    costWei: costWei.toString(),
    costEth: Number(ethers.formatEther(costWei)),
    latencyMs: ended - started,
    status: Number(receipt.status ?? 0),
  };
}

function deriveBenchmarkWallet(index, provider) {
  // Testnet-only deterministic child wallets. Keys are never written to disk.
  // They are derived from the Sepolia-only PRIVATE_KEY so interrupted runs can
  // recover the same participant addresses and avoid losing faucet ETH.
  const base = process.env.PRIVATE_KEY;
  if (!base) throw new Error("PRIVATE_KEY missing in .env");
  const seed = ethers.keccak256(ethers.concat([
    ethers.getBytes(base),
    ethers.toBeHex(index + 1, 32),
    ethers.toUtf8Bytes("FiboChain-Sepolia-Benchmark-v1"),
  ]));
  return new ethers.Wallet(seed, provider);
}

async function topUpWallets(deployer, wallets, details) {
  const target = ethers.parseEther(FUND_PER_WALLET_ETH);
  for (let i = 0; i < wallets.length; i++) {
    const bal = await ethers.provider.getBalance(wallets[i].address);
    if (bal >= target) continue;
    const amount = target - bal;
    const m = await txMetrics(
      deployer.sendTransaction({ to: wallets[i].address, value: amount }),
      "fund-participant", "SETUP", "SETUP", i + 1
    );
    details.push(m);
    console.log(`Funded participant ${i}: ${wallets[i].address} -> ${ethers.formatEther(amount)} ETH`);
  }
}

async function setupDPoS(contract, owner, wallets, details) {
  for (let i = 0; i < wallets.length; i++) {
    const w = wallets[i];
    const already = await contract.isDelegate(w.address);
    if (!already) {
      const did = Number(await contract.delegateCount());
      details.push(await txMetrics(contract.connect(owner).registerDelegate(w.address), "register-delegate", "DPoS", "SETUP", i+1));
      const gid = Number(await contract.userGroupCount());
      details.push(await txMetrics(contract.connect(owner).createUserGroup([w.address]), "create-user-group", "DPoS", "SETUP", i+1));
      details.push(await txMetrics(contract.connect(w).voteForDelegate(gid, did), "activate-delegate", "DPoS", "SETUP", i+1));
    } else {
      const did = Number(await contract.addressToDelegate(w.address));
      const d = await contract.delegates(did);
      if (!d[4]) {
        const gid = Number(await contract.userGroupCount());
        details.push(await txMetrics(contract.connect(owner).createUserGroup([w.address]), "create-user-group", "DPoS", "SETUP", i+1));
        details.push(await txMetrics(contract.connect(w).voteForDelegate(gid, did), "activate-delegate", "DPoS", "SETUP", i+1));
      }
    }
  }
}

async function setupPoS(contract, wallets, details) {
  const minStake = await contract.MIN_STAKE();
  for (let i = 0; i < wallets.length; i++) {
    const w = wallets[i];
    const already = await contract.isValidator(w.address);
    if (!already) {
      details.push(await txMetrics(
        contract.connect(w).registerValidator({ value: minStake }),
        "register-validator", "PoS", "SETUP", i+1
      ));
    }
  }
  return minStake;
}

async function setupPoW(contract, wallets, details) {
  for (let i = 0; i < wallets.length; i++) {
    const w = wallets[i];
    const already = await contract.isMiner(w.address);
    if (!already) {
      details.push(await txMetrics(
        contract.connect(w).registerMiner(i + 1),
        "register-miner", "PoW", "SETUP", i+1
      ));
    }
  }
}

async function activeCount(contract) {
  const s = await contract.getSystemStatus();
  return Number(s[1]);
}

function quorumFor(n) {
  return Number((BigInt(n) * PBFT_THRESHOLD_BPS) / BPS_DENOMINATOR + 1n);
}

async function runOneRecord({ model, contract, wallets, mode, trial, details }) {
  const producer = wallets[(trial - 1) % wallets.length];
  const recordIdx = Number(await contract.getBlockRecordCount());
  const blockHash = ethers.keccak256(ethers.toUtf8Bytes(
    `${model}|${mode}|${trial}|${await contract.getAddress()}|${recordIdx}`
  ));

  const overallStart = Date.now();
  const prod = await txMetrics(
    contract.connect(producer).produceBlocks(blockHash),
    "produce-block-record", model, mode, trial
  );
  details.push(prod);

  let voteGas = 0;
  let voteCostEth = 0;
  let voteLatencyMs = 0;
  let votes = 0;
  const nActive = await activeCount(contract);
  const quorum = quorumFor(nActive);

  if (mode === "PBFT_ON") {
    for (let v = 0; v < quorum; v++) {
      const voter = wallets[v % wallets.length];
      const vm = await txMetrics(
        contract.connect(voter).castPBFTVote(recordIdx),
        "pbft-vote", model, mode, trial
      );
      details.push(vm);
      voteGas += vm.gasUsed;
      voteCostEth += vm.costEth;
      voteLatencyMs += vm.latencyMs;
      votes++;
    }
  }

  const record = await contract.blockRecords(recordIdx);
  const finalized = Boolean(record[5]);
  const overallLatencyMs = Date.now() - overallStart;
  const totalGas = prod.gasUsed + voteGas;
  const totalCostEth = prod.costEth + voteCostEth;

  return {
    model, mode, trial,
    participantCount: nActive,
    quorum,
    votesCast: votes,
    recordIdx,
    finalized,
    productionGas: prod.gasUsed,
    pbftVoteGas: voteGas,
    totalGas,
    productionLatencyMs: prod.latencyMs,
    pbftVoteLatencyMs: voteLatencyMs,
    totalLatencyMs: overallLatencyMs,
    productionCostEth: prod.costEth,
    pbftVoteCostEth: voteCostEth,
    totalCostEth,
    recordRatePerSecond: overallLatencyMs > 0 ? 1000 / overallLatencyMs : 0,
  };
}

function summarize(rows) {
  const groups = {};
  for (const r of rows) {
    const k = `${r.model}|${r.mode}`;
    (groups[k] ||= []).push(r);
  }
  const out = [];
  for (const [k, xs] of Object.entries(groups)) {
    const [model, mode] = k.split("|");
    const totalObservedSec = xs.reduce((s, x) => s + x.totalLatencyMs, 0) / 1000;
    out.push({
      model, mode,
      repetitions: xs.length,
      participants: xs[0].participantCount,
      quorum: xs[0].quorum,
      meanTotalGas: mean(xs.map(x => x.totalGas)),
      sdTotalGas: sd(xs.map(x => x.totalGas)),
      meanProductionGas: mean(xs.map(x => x.productionGas)),
      meanPbftVoteGas: mean(xs.map(x => x.pbftVoteGas)),
      meanLatencyMs: mean(xs.map(x => x.totalLatencyMs)),
      sdLatencyMs: sd(xs.map(x => x.totalLatencyMs)),
      meanProductionLatencyMs: mean(xs.map(x => x.productionLatencyMs)),
      meanPbftVoteLatencyMs: mean(xs.map(x => x.pbftVoteLatencyMs)),
      meanCostEth: mean(xs.map(x => x.totalCostEth)),
      finalizedRate: mean(xs.map(x => x.finalized ? 1 : 0)),
      observedThroughputRecordsPerSec: totalObservedSec > 0 ? xs.length / totalObservedSec : 0,
    });
  }

  // Add paired ON-vs-OFF overhead columns to each model's ON row.
  for (const model of [...new Set(out.map(x => x.model))]) {
    const off = out.find(x => x.model === model && x.mode === "PBFT_OFF");
    const on = out.find(x => x.model === model && x.mode === "PBFT_ON");
    if (off && on) {
      on.gasOverheadPct = off.meanTotalGas > 0 ? ((on.meanTotalGas / off.meanTotalGas) - 1) * 100 : 0;
      on.latencyOverheadPct = off.meanLatencyMs > 0 ? ((on.meanLatencyMs / off.meanLatencyMs) - 1) * 100 : 0;
      on.throughputChangePct = off.observedThroughputRecordsPerSec > 0
        ? ((on.observedThroughputRecordsPerSec / off.observedThroughputRecordsPerSec) - 1) * 100 : 0;
    }
  }
  return out;
}

function writeCsv(file, rows, columns) {
  const lines = [columns.join(",")];
  for (const r of rows) lines.push(columns.map(c => csvSafe(r[c])).join(","));
  fs.writeFileSync(file, lines.join("\n"));
}

async function main() {
  if (PARTICIPANTS < 1) throw new Error("BENCH_PARTICIPANTS must be >= 1");
  if (REPEATS < 1) throw new Error("BENCH_REPEATS must be >= 1");

  const root = path.resolve(__dirname, "..");
  const deployFile = path.join(root, "deployments", "sepolia-operational.json");
  if (!fs.existsSync(deployFile)) {
    throw new Error("Missing deployments/sepolia-operational.json. Run deploy-sepolia.js first.");
  }
  const dep = JSON.parse(fs.readFileSync(deployFile, "utf8"));

  const [deployer] = await ethers.getSigners();
  const provider = ethers.provider;
  const network = await provider.getNetwork();
  if (String(network.chainId) !== String(dep.chainId)) {
    throw new Error(`Deployment chainId=${dep.chainId}, current chainId=${network.chainId}`);
  }

  console.log("=".repeat(80));
  console.log("FIBOCHAIN — SEPOLIA OPERATIONAL PERFORMANCE BENCHMARK");
  console.log(`participants=${PARTICIPANTS}, repeats/condition=${REPEATS}`);
  console.log("PBFT_OFF = production path only; PBFT_ON = production + quorum votes.");
  console.log("This is a contract-level PBFT execution-path ablation, not a replacement of Sepolia consensus.");
  console.log("=".repeat(80));

  const wallets = Array.from({ length: PARTICIPANTS }, (_, i) => deriveBenchmarkWallet(i, provider));
  const txDetails = [];
  await topUpWallets(deployer, wallets, txDetails);

  const DPoS = await ethers.getContractAt("HybridConsensus", dep.deployments.DPoS.address);
  const PoS  = await ethers.getContractAt(dep.deployments.PoS.contractName, dep.deployments.PoS.address);
  const PoW  = await ethers.getContractAt("PBFTPoW", dep.deployments.PoW.address);

  console.log("\nSetting up participants...");
  await setupDPoS(DPoS, deployer, wallets, txDetails);
  const minStake = await setupPoS(PoS, wallets, txDetails);
  await setupPoW(PoW, wallets, txDetails);
  console.log("Active participants configured.");
  console.log("PoS MIN_STAKE used:", ethers.formatEther(minStake), "ETH");

  const models = [
    { model: "DPoS", contract: DPoS },
    { model: "PoS", contract: PoS },
    { model: "PoW", contract: PoW },
  ];

  const trialRows = [];
  for (const m of models) {
    console.log(`\n--- ${m.model} ---`);
    for (let trial = 1; trial <= REPEATS; trial++) {
      // Alternate order to reduce time-order/network-condition bias.
      const order = trial % 2 === 1 ? ["PBFT_OFF", "PBFT_ON"] : ["PBFT_ON", "PBFT_OFF"];
      for (const mode of order) {
        console.log(`${m.model} trial ${trial}/${REPEATS} ${mode}...`);
        const row = await runOneRecord({
          model: m.model,
          contract: m.contract,
          wallets,
          mode,
          trial,
          details: txDetails,
        });
        trialRows.push(row);
        console.log(`  gas=${row.totalGas} latency=${row.totalLatencyMs}ms finalized=${row.finalized}`);
      }
    }
  }

  const summary = summarize(trialRows);
  const resultsDir = path.join(root, "results");
  ensureDir(resultsDir);

  writeCsv(path.join(resultsDir, "operational_trials.csv"), trialRows, [
    "model","mode","trial","participantCount","quorum","votesCast","recordIdx","finalized",
    "productionGas","pbftVoteGas","totalGas","productionLatencyMs","pbftVoteLatencyMs","totalLatencyMs",
    "productionCostEth","pbftVoteCostEth","totalCostEth","recordRatePerSecond"
  ]);

  writeCsv(path.join(resultsDir, "transaction_details.csv"), txDetails, [
    "timestamp","model","mode","trial","phase","txHash","blockNumber","gasUsed","gasPriceWei",
    "costWei","costEth","latencyMs","status"
  ]);

  writeCsv(path.join(resultsDir, "operational_summary.csv"), summary, [
    "model","mode","repetitions","participants","quorum","meanTotalGas","sdTotalGas","meanProductionGas",
    "meanPbftVoteGas","meanLatencyMs","sdLatencyMs","meanProductionLatencyMs","meanPbftVoteLatencyMs",
    "meanCostEth","finalizedRate","observedThroughputRecordsPerSec","gasOverheadPct","latencyOverheadPct",
    "throughputChangePct"
  ]);

  const metadata = {
    createdAt: nowIso(),
    network: network.name,
    chainId: network.chainId.toString(),
    deployer: deployer.address,
    participants: PARTICIPANTS,
    repeatsPerCondition: REPEATS,
    fundPerParticipantEth: FUND_PER_WALLET_ETH,
    participantAddresses: wallets.map(w => w.address),
    posMinStakeEth: ethers.formatEther(minStake),
    usesScaledPoSStake: Boolean(dep.usesScaledPoSStake),
    interpretation: {
      PBFT_OFF: "produceBlocks only; record intentionally left unconfirmed",
      PBFT_ON: "produceBlocks followed by the contract's quorum number of castPBFTVote transactions",
      throughput: "client-observed finalized/produced record rate under sequential receipt waiting",
      warning: "Sepolia's own Ethereum consensus is unchanged; PBFT here is application/contract-level confirmation logic."
    }
  };
  fs.writeFileSync(path.join(resultsDir, "experiment_metadata.json"), JSON.stringify(metadata, null, 2));

  console.log("\n" + "=".repeat(80));
  console.log("SUMMARY");
  for (const s of summary) {
    console.log(`${s.model.padEnd(4)} ${s.mode.padEnd(8)} gas=${s.meanTotalGas.toFixed(0)} latency=${s.meanLatencyMs.toFixed(0)}ms ` +
      `throughput=${s.observedThroughputRecordsPerSec.toFixed(4)} rec/s finalized=${s.finalizedRate.toFixed(2)}`);
    if (s.mode === "PBFT_ON") {
      console.log(`     overhead: gas=${(s.gasOverheadPct ?? 0).toFixed(2)}% latency=${(s.latencyOverheadPct ?? 0).toFixed(2)}% ` +
        `throughput=${(s.throughputChangePct ?? 0).toFixed(2)}%`);
    }
  }
  console.log("=".repeat(80));
  console.log("Saved results/operational_trials.csv");
  console.log("Saved results/transaction_details.csv");
  console.log("Saved results/operational_summary.csv");
  console.log("Saved results/experiment_metadata.json");
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
