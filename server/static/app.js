const LAYERS = ["control-plane", "nodes", "workloads", "network"];
const REFRESH_MS = 5 * 60 * 1000; // 5 minutes

let currentLayer = "control-plane";
let lastScan = null;

// --- DOM helpers ---
const $ = id => document.getElementById(id);

function colorize(text) {
  return text
    .split("\n")
    .map(line => {
      const esc = line.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
      if (/\[CRIT\]/.test(esc))    return `<span class="line-crit">${esc}</span>`;
      if (/\[WARN\]/.test(esc))    return `<span class="line-warn">${esc}</span>`;
      if (/\[OK\]/.test(esc))      return `<span class="line-ok">${esc}</span>`;
      if (/\[INFO\]/.test(esc))    return `<span class="line-info">${esc}</span>`;
      if (/━/.test(esc))           return `<span class="line-section">${esc}</span>`;
      return esc;
    })
    .join("\n");
}

function badgeClass(crit, warn) {
  if (crit > 0) return "crit";
  if (warn > 0) return "warn";
  return "ok";
}

function badgeText(crit, warn) {
  if (crit > 0) return `${crit} crit`;
  if (warn > 0) return `${warn} warn`;
  return "ok";
}

function renderScan(scan) {
  lastScan = scan;
  const s = scan.summary;

  // Summary bar
  $("stat-ok").textContent   = s.ok;
  $("stat-warn").textContent = s.warn;
  $("stat-crit").textContent = s.crit;

  const ts = new Date(s.ran_at);
  $("scan-time").textContent = `Last scan: ${ts.toLocaleTimeString()}`;

  // Live badge
  const liveBadge = $("live-badge");
  if (s.live_mode) {
    liveBadge.textContent = "● Live";
    liveBadge.className = "live";
  } else {
    liveBadge.textContent = "○ Guide-only";
    liveBadge.className = "guide";
  }

  // Tab badges
  LAYERS.forEach(layer => {
    const r = scan.layers[layer];
    const badge = $(`badge-${layer}`);
    if (!badge || !r) return;
    badge.textContent = badgeText(r.crit, r.warn);
    badge.className = `badge ${badgeClass(r.crit, r.warn)}`;
  });

  // Render current tab
  renderLayer(currentLayer);

  $("output-container").style.display = "block";
  $("empty-state").style.display = "none";
}

function renderLayer(layer) {
  if (!lastScan) return;
  const result = lastScan.layers[layer];
  if (!result) return;
  $("output").innerHTML = colorize(result.text);
}

function setLoading(on) {
  $("spinner").style.display = on ? "block" : "none";
  $("output-container").style.display = on ? "none" : (lastScan ? "block" : "none");
  $("run-btn").disabled = on;
}

// --- API calls ---
async function fetchCache() {
  const res = await fetch("/api/cache");
  if (!res.ok) throw new Error(res.statusText);
  return res.json();
}

async function fetchScan() {
  const res = await fetch("/api/scan");
  if (!res.ok) throw new Error(res.statusText);
  return res.json();
}

async function runNow() {
  setLoading(true);
  try {
    const scan = await fetchScan();
    renderScan(scan);
  } catch (e) {
    console.error("Scan failed:", e);
  } finally {
    setLoading(false);
  }
}

// --- Init ---
async function init() {
  // Load cached result immediately (no cluster hit)
  try {
    const scan = await fetchCache();
    renderScan(scan);
  } catch {
    $("empty-state").style.display = "block";
  }

  // Auto-refresh every 5 minutes (uses cache, re-triggers scan server-side only if stale)
  setInterval(async () => {
    try {
      const scan = await fetchCache();
      renderScan(scan);
    } catch {/* silent */}
  }, REFRESH_MS);
}

// --- Event listeners ---
$("run-btn").addEventListener("click", runNow);

document.querySelectorAll(".tab").forEach(tab => {
  tab.addEventListener("click", () => {
    document.querySelectorAll(".tab").forEach(t => t.classList.remove("active"));
    tab.classList.add("active");
    currentLayer = tab.dataset.layer;
    renderLayer(currentLayer);
  });
});

init();
