<?php
// =============================================================================
// monitor.php — Monitor en directo del balanceo NGINX → Apache1/Apache2
// Colocar en /mnt/webdata/monitor.php (almacenamiento OCFS2 compartido)
// =============================================================================

// ── MODO API: responde JSON a las peticiones AJAX del frontend ────────────────
if (isset($_GET['api'])) {
    header('Content-Type: application/json; charset=utf-8');
    header('Cache-Control: no-store');
    $t = microtime(true);
    echo json_encode([
        'ip'       => $_SERVER['SERVER_ADDR'] ?? 'desconocida',
        'host'     => gethostname(),
        'ts'       => date('H:i:s') . '.' . str_pad((int)(($t - floor($t)) * 1000), 3, '0', STR_PAD_LEFT),
        'ms'       => null,   // el cliente calcula la latencia
    ]);
    exit;
}
?>
<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Monitor de Balanceo — CDA ID-11</title>
<style>
  /* ── Reset y tipografía ── */
  *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    font-family: 'Segoe UI', system-ui, sans-serif;
    background: #0f1117;
    color: #e2e8f0;
    min-height: 100vh;
    display: flex;
    flex-direction: column;
    align-items: center;
    padding: 2rem 1rem;
    gap: 1.5rem;
  }

  /* ── Cabecera ── */
  header { text-align: center; }
  header h1 { font-size: 1.6rem; font-weight: 700; letter-spacing: .04em; }
  header p  { color: #94a3b8; font-size: .85rem; margin-top: .3rem; }

  /* ── Tarjetas de estado por servidor ── */
  .cards {
    display: flex; gap: 1.2rem; flex-wrap: wrap; justify-content: center;
    width: 100%; max-width: 700px;
  }
  .card {
    flex: 1; min-width: 220px;
    background: #1e2330;
    border: 2px solid #2d3348;
    border-radius: 12px;
    padding: 1.2rem 1.4rem;
    transition: border-color .3s, box-shadow .3s;
  }
  .card.apache1 { --accent: #38bdf8; }
  .card.apache2 { --accent: #a78bfa; }
  .card.active  { border-color: var(--accent); box-shadow: 0 0 18px color-mix(in srgb, var(--accent) 40%, transparent); }
  .card .label  { font-size: .7rem; text-transform: uppercase; letter-spacing: .1em; color: #64748b; margin-bottom: .4rem; }
  .card .name   { font-size: 1.1rem; font-weight: 700; color: var(--accent); }
  .card .ip     { font-size: .8rem; color: #94a3b8; margin-top: .15rem; font-family: monospace; }
  .card .count  { margin-top: .9rem; font-size: 2rem; font-weight: 800; color: var(--accent); line-height: 1; }
  .card .pct    { font-size: .8rem; color: #94a3b8; margin-top: .1rem; }

  /* ── Barra de distribución ── */
  .distrib-wrap { width: 100%; max-width: 700px; }
  .distrib-label { font-size: .75rem; color: #64748b; text-transform: uppercase; letter-spacing: .1em; margin-bottom: .5rem; }
  .distrib-bar {
    display: flex; height: 22px; border-radius: 6px; overflow: hidden; background: #1e2330;
  }
  .distrib-bar .seg1 { background: #38bdf8; transition: width .4s ease; }
  .distrib-bar .seg2 { background: #a78bfa; transition: width .4s ease; }

  /* ── Controles ── */
  .controls {
    display: flex; gap: .8rem; flex-wrap: wrap; justify-content: center;
    width: 100%; max-width: 700px;
  }
  button {
    padding: .55rem 1.3rem; border: none; border-radius: 8px;
    font-size: .9rem; font-weight: 600; cursor: pointer; transition: opacity .2s, transform .1s;
  }
  button:active { transform: scale(.97); }
  button:disabled { opacity: .4; cursor: default; }
  #btnStart  { background: #22c55e; color: #000; }
  #btnStop   { background: #ef4444; color: #fff; }
  #btnReset  { background: #334155; color: #e2e8f0; }
  .speed-wrap { display: flex; align-items: center; gap: .5rem; font-size: .85rem; color: #94a3b8; }
  #speedRange { accent-color: #38bdf8; }

  /* ── Log de peticiones ── */
  .log-header {
    display: flex; justify-content: space-between; align-items: center;
    width: 100%; max-width: 700px; font-size: .75rem; color: #64748b;
    text-transform: uppercase; letter-spacing: .1em;
  }
  #logWrap {
    width: 100%; max-width: 700px; max-height: 260px; overflow-y: auto;
    background: #1e2330; border-radius: 10px; padding: .6rem;
    display: flex; flex-direction: column; gap: .3rem;
    scroll-behavior: smooth;
  }
  .log-row {
    display: flex; align-items: center; gap: .6rem;
    font-size: .78rem; font-family: monospace;
    background: #0f1117; border-radius: 6px; padding: .35rem .6rem;
    animation: fadeIn .2s ease;
  }
  @keyframes fadeIn { from { opacity:0; transform:translateY(-4px); } to { opacity:1; } }
  .badge {
    padding: .15rem .5rem; border-radius: 4px; font-size: .7rem;
    font-weight: 700; white-space: nowrap;
  }
  .badge.apache1 { background: #0ea5e920; color: #38bdf8; border: 1px solid #38bdf840; }
  .badge.apache2 { background: #8b5cf620; color: #a78bfa; border: 1px solid #a78bfa40; }
  .log-ts   { color: #475569; flex-shrink: 0; }
  .log-host { color: #94a3b8; }
  .log-ms   { color: #64748b; margin-left: auto; flex-shrink: 0; }

  /* ── Pie ── */
  footer { font-size: .72rem; color: #334155; margin-top: auto; }
</style>
</head>
<body>

<header>
  <h1>⚖️ Monitor de Balanceo de Carga</h1>
  <p>CDA · ID-11 · NGINX Round-Robin → Apache1 + Apache2 · OCFS2/iSCSI</p>
</header>

<!-- Tarjetas de servidor -->
<div class="cards">
  <div class="card apache1" id="card1">
    <div class="label">Servidor 1</div>
    <div class="name">apache1</div>
    <div class="ip">10.10.10.11</div>
    <div class="count" id="cnt1">0</div>
    <div class="pct" id="pct1">— peticiones</div>
  </div>
  <div class="card apache2" id="card2">
    <div class="label">Servidor 2</div>
    <div class="name">apache2</div>
    <div class="ip">10.10.10.22</div>
    <div class="count" id="cnt2">0</div>
    <div class="pct" id="pct2">— peticiones</div>
  </div>
</div>

<!-- Barra distribución -->
<div class="distrib-wrap">
  <div class="distrib-label">Distribución de carga</div>
  <div class="distrib-bar">
    <div class="seg1" id="seg1" style="width:50%"></div>
    <div class="seg2" id="seg2" style="width:50%"></div>
  </div>
</div>

<!-- Controles -->
<div class="controls">
  <button id="btnStart">▶ Iniciar test</button>
  <button id="btnStop"  disabled>⏹ Detener</button>
  <button id="btnReset">↺ Resetear</button>
  <div class="speed-wrap">
    <span>Velocidad</span>
    <input type="range" id="speedRange" min="100" max="2000" value="600" step="100">
    <span id="speedVal">600 ms</span>
  </div>
</div>

<!-- Log -->
<div class="log-header">
  <span>Log de peticiones</span>
  <span id="totalLabel">Total: 0</span>
</div>
<div id="logWrap"></div>

<footer>Fichero servido desde almacenamiento OCFS2 compartido · <?= $_SERVER['SERVER_ADDR'] ?? 'N/A' ?> (carga actual)</footer>

<script>
// ── Estado ──────────────────────────────────────────────────────────────────
const state = { counts: {}, total: 0, timer: null, running: false };

// Mapeo IP → clase CSS y nombre de tarjeta
const SERVERS = {
  '10.10.10.11': { cls: 'apache1', card: 'card1', cnt: 'cnt1', pct: 'pct1', seg: 'seg1' },
  '10.10.10.22': { cls: 'apache2', card: 'card2', cnt: 'cnt2', pct: 'pct2', seg: 'seg2' },
};
// Fallback para IPs no reconocidas (despliegue con IPs distintas)
function serverKey(ip) {
  if (SERVERS[ip]) return ip;
  // Si hay solo una IP nueva, la asignamos dinámicamente
  const known = Object.keys(state.counts);
  if (known.length === 0 || known.includes(ip)) return ip;
  return ip; // guardamos tal cual
}

// ── UI helpers ───────────────────────────────────────────────────────────────
function flashCard(ip) {
  // Quitar active de todas
  document.querySelectorAll('.card').forEach(c => c.classList.remove('active'));
  const info = SERVERS[ip];
  if (info) document.getElementById(info.card).classList.add('active');
  // Quitar active tras 400ms
  setTimeout(() => document.querySelectorAll('.card').forEach(c => c.classList.remove('active')), 400);
}

function updateCounters() {
  const total = state.total;
  document.getElementById('totalLabel').textContent = `Total: ${total}`;

  let seg1pct = 50, seg2pct = 50;

  Object.entries(SERVERS).forEach(([ip, info]) => {
    const n = state.counts[ip] || 0;
    const pct = total > 0 ? ((n / total) * 100).toFixed(1) : '0.0';
    document.getElementById(info.cnt).textContent = n;
    document.getElementById(info.pct).textContent = `${pct}% (${n} pet.)`;
  });

  // Barra de distribución
  const n1 = state.counts['10.10.10.11'] || 0;
  const n2 = state.counts['10.10.10.22'] || 0;
  if (total > 0) {
    seg1pct = (n1 / total * 100).toFixed(1);
    seg2pct = (n2 / total * 100).toFixed(1);
  }
  document.getElementById('seg1').style.width = seg1pct + '%';
  document.getElementById('seg2').style.width = seg2pct + '%';
}

function addLogRow(ip, host, ts, ms) {
  const wrap = document.getElementById('logWrap');
  const info = SERVERS[ip] || { cls: 'apache1' };
  const row = document.createElement('div');
  row.className = 'log-row';
  row.innerHTML =
    `<span class="badge ${info.cls}">${ip}</span>` +
    `<span class="log-ts">${ts}</span>` +
    `<span class="log-host">${host}</span>` +
    `<span class="log-ms">${ms} ms</span>`;
  wrap.prepend(row);           // más reciente arriba
  // Limitar log a 200 filas
  while (wrap.children.length > 200) wrap.removeChild(wrap.lastChild);
}

// ── Petición al API PHP ───────────────────────────────────────────────────────
async function doRequest() {
  const t0 = performance.now();
  try {
    const resp = await fetch('?api=1', { cache: 'no-store' });
    const data = await resp.json();
    const ms = Math.round(performance.now() - t0);
    const ip = data.ip;

    state.counts[ip] = (state.counts[ip] || 0) + 1;
    state.total++;

    flashCard(ip);
    updateCounters();
    addLogRow(ip, data.host, data.ts, ms);
  } catch (e) {
    // Error de red — lo mostramos brevemente en el log
    const wrap = document.getElementById('logWrap');
    const row = document.createElement('div');
    row.className = 'log-row';
    row.style.color = '#ef4444';
    row.textContent = `⚠ Error de red: ${e.message}`;
    wrap.prepend(row);
  }
}

// ── Control del test ─────────────────────────────────────────────────────────
function startTest() {
  if (state.running) return;
  state.running = true;
  document.getElementById('btnStart').disabled = true;
  document.getElementById('btnStop').disabled  = false;

  const interval = parseInt(document.getElementById('speedRange').value, 10);
  doRequest(); // primera petición inmediata
  state.timer = setInterval(doRequest, interval);
}

function stopTest() {
  clearInterval(state.timer);
  state.running = false;
  document.getElementById('btnStart').disabled = false;
  document.getElementById('btnStop').disabled  = true;
}

function resetAll() {
  stopTest();
  state.counts = {};
  state.total  = 0;
  document.getElementById('logWrap').innerHTML = '';
  updateCounters();
  document.getElementById('seg1').style.width = '50%';
  document.getElementById('seg2').style.width = '50%';
}

// ── Eventos ───────────────────────────────────────────────────────────────────
document.getElementById('btnStart').addEventListener('click', startTest);
document.getElementById('btnStop').addEventListener('click', stopTest);
document.getElementById('btnReset').addEventListener('click', resetAll);
document.getElementById('speedRange').addEventListener('input', function () {
  document.getElementById('speedVal').textContent = this.value + ' ms';
  if (state.running) {
    clearInterval(state.timer);
    state.timer = setInterval(doRequest, parseInt(this.value, 10));
  }
});
</script>

</body>
</html>
