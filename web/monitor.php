<?php
// =============================================================================
// monitor.php — Monitor de Salud del Clúster Web (CDA-11)
// Endpoint API: ?api=1  → JSON con estado de iSCSI, OCFS2, Apache, disco
// UI principal: Visualización en tiempo real del clúster y balanceo
// =============================================================================

// ---------------------------------------------------------------------------
// ENDPOINT API: devuelve JSON con el estado de salud del nodo actual
// ---------------------------------------------------------------------------
if (isset($_GET['api']) && $_GET['api'] === '1') {
    header('Content-Type: application/json; charset=utf-8');
    header('Access-Control-Allow-Origin: *');

    $iscsi_raw    = @shell_exec('iscsiadm -m session 2>/dev/null') ?: '';
    $iscsi_ok     = !empty(trim($iscsi_raw));

    $mount_raw    = @shell_exec('mount 2>/dev/null') ?: '';
    $ocfs2_ok     = (bool)preg_match('/\bocfs2\b/', $mount_raw);

    $df_raw       = @shell_exec('df -h /mnt/webdata 2>/dev/null') ?: '';
    $df_lines     = array_filter(explode("\n", trim($df_raw)));
    $df_data      = count($df_lines) > 1 ? preg_split('/\s+/', trim(end($df_lines))) : [];

    $apache_procs = intval(@shell_exec('pgrep -c apache2 2>/dev/null') ?: '0');

    $idx_exists   = file_exists('/mnt/webdata/index.php');
    $idx_mtime    = $idx_exists ? date('H:i:s', filemtime('/mnt/webdata/index.php')) : null;

    $o2cb_raw     = @shell_exec('o2cb list-clusters 2>/dev/null') ?: '';
    $cluster_ok   = (bool)preg_match('/webcluster/', $o2cb_raw);

    $raid_raw     = @shell_exec('cat /proc/mdstat 2>/dev/null') ?: '';
    $raid_active  = (bool)preg_match('/\[U+\]/', $raid_raw);

    $iscsi_target = '';
    if (preg_match('/iqn\.[^\s]+/', $iscsi_raw, $m)) {
        $iscsi_target = $m[0];
    }

    echo json_encode([
        'node'         => gethostname(),
        'ip'           => $_SERVER['SERVER_ADDR'] ?? gethostbyname(gethostname()),
        'timestamp'    => date('Y-m-d H:i:s'),
        'iscsi'        => [
            'ok'     => $iscsi_ok,
            'target' => $iscsi_target,
            'raw'    => trim($iscsi_raw),
        ],
        'ocfs2'        => [
            'ok'         => $ocfs2_ok,
            'cluster_ok' => $cluster_ok,
            'mount_line' => $ocfs2_ok ? (preg_match('/[^\s]+\s+on\s+\/mnt\/webdata[^\n]*/m', $mount_raw, $mm) ? $mm[0] : '') : '',
        ],
        'disk'         => [
            'size'  => $df_data[1] ?? 'N/A',
            'used'  => $df_data[2] ?? 'N/A',
            'avail' => $df_data[3] ?? 'N/A',
            'pct'   => $df_data[4] ?? 'N/A',
        ],
        'apache'       => [
            'ok'    => $apache_procs > 0,
            'procs' => $apache_procs,
        ],
        'shared_fs'    => [
            'index_exists' => $idx_exists,
            'index_mtime'  => $idx_mtime,
        ],
    ], JSON_PRETTY_PRINT);
    exit;
}
?>
<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Monitor Clúster Web — CDA-11</title>
<style>
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    font-family: 'Segoe UI', Arial, sans-serif;
    background: #0d1117;
    color: #c9d1d9;
    min-height: 100vh;
  }
  header {
    background: #161b22;
    border-bottom: 1px solid #30363d;
    padding: 16px 24px;
    display: flex;
    align-items: center;
    justify-content: space-between;
  }
  header h1 { font-size: 1.2rem; color: #58a6ff; font-weight: 600; }
  header .sub { font-size: 0.8rem; color: #8b949e; margin-top: 2px; }
  .status-dot { width: 10px; height: 10px; border-radius: 50%; display: inline-block; margin-right: 6px; }
  .dot-green  { background: #3fb950; box-shadow: 0 0 6px #3fb950; }
  .dot-red    { background: #f85149; box-shadow: 0 0 6px #f85149; }
  .dot-yellow { background: #d29922; box-shadow: 0 0 6px #d29922; }
  .dot-grey   { background: #484f58; }

  .container { max-width: 1100px; margin: 0 auto; padding: 24px; }

  .grid-2 { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; margin-bottom: 16px; }
  @media (max-width: 700px) { .grid-2 { grid-template-columns: 1fr; } }

  .card {
    background: #161b22;
    border: 1px solid #30363d;
    border-radius: 8px;
    padding: 18px;
  }
  .card h2 {
    font-size: 0.85rem;
    text-transform: uppercase;
    letter-spacing: 0.05em;
    color: #8b949e;
    margin-bottom: 14px;
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .card h2 .icon { font-size: 1rem; }

  .node-name { font-size: 1.3rem; font-weight: 700; color: #f0f6fc; margin-bottom: 8px; }
  .node-ip   { font-size: 0.85rem; color: #8b949e; margin-bottom: 12px; }

  .checks { display: flex; flex-direction: column; gap: 6px; }
  .check-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    font-size: 0.85rem;
    padding: 5px 8px;
    background: #0d1117;
    border-radius: 4px;
  }
  .check-label { color: #8b949e; }
  .check-val   { font-weight: 600; }
  .ok    { color: #3fb950; }
  .fail  { color: #f85149; }
  .warn  { color: #d29922; }
  .muted { color: #484f58; }

  .section-title {
    font-size: 0.9rem;
    font-weight: 600;
    color: #58a6ff;
    margin: 20px 0 10px;
    padding-bottom: 6px;
    border-bottom: 1px solid #21262d;
  }

  /* Distribución de requests */
  .dist-bar-wrap { margin-top: 8px; }
  .dist-label { font-size: 0.78rem; color: #8b949e; margin-bottom: 4px; }
  .dist-bar { display: flex; height: 24px; border-radius: 4px; overflow: hidden; }
  .dist-seg { display: flex; align-items: center; justify-content: center;
              font-size: 0.75rem; font-weight: 700; color: #fff; transition: width 0.4s; }
  .seg-apache1 { background: #1f6feb; }
  .seg-apache2 { background: #388bfd; }
  .seg-empty   { background: #21262d; color: #484f58; width: 100%; }

  /* Log de requests */
  #req-log {
    background: #0d1117;
    border: 1px solid #21262d;
    border-radius: 6px;
    padding: 10px 12px;
    font-family: 'Consolas', 'Courier New', monospace;
    font-size: 0.78rem;
    max-height: 220px;
    overflow-y: auto;
    line-height: 1.6;
  }
  #req-log .entry { border-bottom: 1px solid #161b22; padding: 2px 0; }
  #req-log .ts    { color: #484f58; }
  #req-log .node  { font-weight: 700; }
  #req-log .n1    { color: #58a6ff; }
  #req-log .n2    { color: #3fb950; }
  #req-log .err   { color: #f85149; }

  /* OCFS2 proof */
  .ocfs2-proof {
    display: flex; gap: 8px; flex-wrap: wrap; margin-top: 8px;
  }
  .ocfs2-badge {
    background: #0d1117;
    border: 1px solid #30363d;
    border-radius: 20px;
    padding: 4px 12px;
    font-size: 0.78rem;
    display: flex; align-items: center; gap: 6px;
  }

  /* Controles */
  .controls {
    display: flex; gap: 10px; align-items: center;
    margin-bottom: 16px; flex-wrap: wrap;
  }
  button {
    background: #21262d;
    border: 1px solid #30363d;
    color: #c9d1d9;
    padding: 7px 16px;
    border-radius: 6px;
    font-size: 0.85rem;
    cursor: pointer;
    transition: background 0.2s;
  }
  button:hover { background: #30363d; }
  button.primary { background: #1f6feb; border-color: #1f6feb; color: #fff; }
  button.primary:hover { background: #388bfd; }
  #auto-label { font-size: 0.82rem; color: #8b949e; }
  #last-update { font-size: 0.78rem; color: #484f58; margin-left: auto; }

  .spinner {
    display: inline-block;
    width: 12px; height: 12px;
    border: 2px solid #30363d;
    border-top-color: #58a6ff;
    border-radius: 50%;
    animation: spin 0.8s linear infinite;
    vertical-align: middle;
    margin-right: 4px;
  }
  @keyframes spin { to { transform: rotate(360deg); } }

  .full-width { grid-column: 1 / -1; }
  .tag {
    display: inline-block;
    background: #21262d;
    border-radius: 4px;
    padding: 1px 6px;
    font-size: 0.72rem;
    color: #8b949e;
    margin-left: 4px;
  }
</style>
</head>
<body>

<header>
  <div>
    <h1>⚡ Monitor Clúster Web — CDA-11</h1>
    <div class="sub">NGINX Round-Robin · iSCSI + OCFS2/RAID5 · ESEI Uvigo 2025/26</div>
  </div>
  <div style="text-align:right">
    <div id="cluster-badge" style="font-size:0.85rem">
      <span class="status-dot dot-grey" id="cluster-dot"></span>
      <span id="cluster-status-text">Iniciando...</span>
    </div>
  </div>
</header>

<div class="container">

  <div class="controls">
    <button class="primary" onclick="fetchAll()">↻ Actualizar ahora</button>
    <button onclick="startBurst()">▶ Prueba de balanceo (10 req)</button>
    <button onclick="clearLog()">✕ Limpiar log</button>
    <label id="auto-label">
      <input type="checkbox" id="auto-refresh" checked onchange="toggleAuto()">
      Auto-refresh (5s)
    </label>
    <span id="last-update"></span>
  </div>

  <div class="grid-2" id="node-cards">
    <!-- Tarjetas de nodos se generan dinámicamente -->
    <div class="card"><div style="color:#484f58;font-size:0.85rem"><span class="spinner"></span> Cargando nodos...</div></div>
    <div class="card"><div style="color:#484f58;font-size:0.85rem"><span class="spinner"></span> Cargando nodos...</div></div>
  </div>

  <div class="card" style="margin-bottom:16px">
    <h2><span class="icon">📊</span> Distribución de peticiones (sesión actual)</h2>
    <div class="dist-bar-wrap">
      <div class="dist-label" id="dist-label">Sin datos todavía — pulsa "Prueba de balanceo"</div>
      <div class="dist-bar" id="dist-bar">
        <div class="dist-seg seg-empty">Sin datos</div>
      </div>
    </div>
    <div class="ocfs2-proof" id="ocfs2-proof" style="margin-top:14px">
      <div class="ocfs2-badge"><span class="status-dot dot-grey"></span> Almacenamiento compartido: pendiente de verificar</div>
    </div>
  </div>

  <div class="card">
    <h2><span class="icon">📋</span> Log de peticiones en tiempo real</h2>
    <div id="req-log"><span style="color:#484f58">— Esperando peticiones...</span></div>
  </div>

</div>

<script>
// ---------------------------------------------------------------------------
// CONFIGURACIÓN
// ---------------------------------------------------------------------------
const NODES = [
  { name: 'apache1', url: 'http://localhost:8081/monitor.php?api=1', color: '#1f6feb' },
  { name: 'apache2', url: 'http://localhost:8082/monitor.php?api=1', color: '#388bfd' },
];
const BALANCER_URL = 'http://localhost:8080/';

let autoTimer = null;
let reqCounts = { apache1: 0, apache2: 0, errors: 0 };
let nodeData   = { apache1: null, apache2: null };

// ---------------------------------------------------------------------------
// FETCH DEL ESTADO DE UN NODO
// ---------------------------------------------------------------------------
async function fetchNode(node) {
  const ctrl = new AbortController();
  const tid  = setTimeout(() => ctrl.abort(), 5000);
  try {
    const r = await fetch(node.url, { signal: ctrl.signal });
    clearTimeout(tid);
    if (!r.ok) throw new Error('HTTP ' + r.status);
    return await r.json();
  } catch(e) {
    clearTimeout(tid);
    return null;
  }
}

// ---------------------------------------------------------------------------
// RENDERIZADO DE UNA TARJETA DE NODO
// ---------------------------------------------------------------------------
function renderCard(node, data) {
  const ok  = v => `<span class="check-val ok">✓ ${v}</span>`;
  const fail= v => `<span class="check-val fail">✗ ${v}</span>`;
  const na  = ()=> `<span class="check-val muted">N/A</span>`;

  if (!data) {
    return `
      <div class="card">
        <h2><span class="icon">🖥️</span> ${node.name.toUpperCase()} <span class="tag">OFFLINE</span></h2>
        <div class="node-name" style="color:#f85149">${node.name}</div>
        <div class="node-ip" style="color:#f85149">Sin respuesta</div>
        <div class="checks">
          <div class="check-row"><span class="check-label">Estado</span>${fail('No accesible')}</div>
        </div>
      </div>`;
  }

  const iscsiOk   = data.iscsi?.ok;
  const ocfs2Ok   = data.ocfs2?.ok;
  const clusterOk = data.ocfs2?.cluster_ok;
  const apacheOk  = data.apache?.ok;
  const idxOk     = data.shared_fs?.index_exists;

  const allOk = iscsiOk && ocfs2Ok && apacheOk;
  const dotClass = allOk ? 'dot-green' : (iscsiOk ? 'dot-yellow' : 'dot-red');

  return `
    <div class="card">
      <h2>
        <span class="icon">🖥️</span>
        ${data.node?.toUpperCase() || node.name.toUpperCase()}
        <span class="status-dot ${dotClass}" style="margin-left:4px"></span>
      </h2>
      <div class="node-name">${data.node || node.name}</div>
      <div class="node-ip">${data.ip || '—'} &nbsp;·&nbsp; ${data.timestamp || ''}</div>
      <div class="checks">
        <div class="check-row">
          <span class="check-label">iSCSI Session</span>
          ${iscsiOk ? ok('Conectado') : fail('Sin sesión')}
        </div>
        <div class="check-row">
          <span class="check-label">iSCSI Target</span>
          <span class="check-val muted" style="font-size:0.72rem;max-width:200px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap" title="${data.iscsi?.target||''}">
            ${data.iscsi?.target ? data.iscsi.target.split(':').pop() : '—'}
          </span>
        </div>
        <div class="check-row">
          <span class="check-label">OCFS2 montado</span>
          ${ocfs2Ok ? ok('/mnt/webdata') : fail('No montado')}
        </div>
        <div class="check-row">
          <span class="check-label">o2cb cluster</span>
          ${clusterOk ? ok('webcluster') : fail('Sin quórum')}
        </div>
        <div class="check-row">
          <span class="check-label">Apache2</span>
          ${apacheOk ? ok(data.apache.procs + ' proc.') : fail('Parado')}
        </div>
        <div class="check-row">
          <span class="check-label">index.php compartido</span>
          ${idxOk ? ok('Presente (' + (data.shared_fs?.index_mtime||'') + ')') : fail('No encontrado')}
        </div>
        <div class="check-row">
          <span class="check-label">Disco (uso)</span>
          <span class="check-val ${data.disk?.pct && parseInt(data.disk.pct)>85 ? 'warn' : 'ok'}">
            ${data.disk?.used||'?'} / ${data.disk?.size||'?'} (${data.disk?.pct||'?'})
          </span>
        </div>
      </div>
    </div>`;
}

// ---------------------------------------------------------------------------
// ACTUALIZACIÓN GLOBAL
// ---------------------------------------------------------------------------
async function fetchAll() {
  document.getElementById('last-update').textContent = '⏳ Actualizando...';
  const [d1, d2] = await Promise.all(NODES.map(fetchNode));
  nodeData.apache1 = d1;
  nodeData.apache2 = d2;

  document.getElementById('node-cards').innerHTML =
    renderCard(NODES[0], d1) + renderCard(NODES[1], d2);

  updateClusterBadge(d1, d2);
  updateOCFS2Proof(d1, d2);
  document.getElementById('last-update').textContent =
    'Última actualización: ' + new Date().toLocaleTimeString('es-ES');
}

function updateClusterBadge(d1, d2) {
  const dot  = document.getElementById('cluster-dot');
  const txt  = document.getElementById('cluster-status-text');
  const ok1  = d1 && d1.iscsi?.ok && d1.ocfs2?.ok && d1.apache?.ok;
  const ok2  = d2 && d2.iscsi?.ok && d2.ocfs2?.ok && d2.apache?.ok;
  if (ok1 && ok2) {
    dot.className = 'status-dot dot-green';
    txt.textContent = 'Clúster OK — 2/2 nodos activos';
  } else if (ok1 || ok2) {
    dot.className = 'status-dot dot-yellow';
    txt.textContent = 'Clúster degradado — 1/2 nodos activos';
  } else {
    dot.className = 'status-dot dot-red';
    txt.textContent = 'Clúster sin nodos activos';
  }
}

function updateOCFS2Proof(d1, d2) {
  const wrap = document.getElementById('ocfs2-proof');
  const nodes = [
    { label: 'APACHE1', data: d1 },
    { label: 'APACHE2', data: d2 },
  ];
  wrap.innerHTML = nodes.map(n => {
    const oc = n.data?.ocfs2?.ok;
    const cl = n.data?.ocfs2?.cluster_ok;
    const dotC = (oc && cl) ? 'dot-green' : (!n.data ? 'dot-grey' : 'dot-red');
    const status = !n.data ? 'offline' : (oc && cl ? 'OCFS2 ✓ cluster ✓' : (oc ? 'montado, sin quórum' : 'no montado'));
    return `<div class="ocfs2-badge">
      <span class="status-dot ${dotC}"></span>
      <strong>${n.label}</strong>: ${status}
    </div>`;
  }).join('') + `<div class="ocfs2-badge" style="border-color:#1f6feb;color:#58a6ff">
    <span>💾</span> Mismo FS compartido vía iSCSI + OCFS2 (RAID5)
  </div>`;
}

// ---------------------------------------------------------------------------
// PRUEBA DE BALANCEO
// ---------------------------------------------------------------------------
async function doRequest() {
  const ctrl = new AbortController();
  const tid  = setTimeout(() => ctrl.abort(), 5000);
  const ts   = new Date().toLocaleTimeString('es-ES');
  try {
    const r = await fetch(BALANCER_URL, { signal: ctrl.signal, cache: 'no-store' });
    clearTimeout(tid);
    const txt = await r.text();
    const ipMatch   = txt.match(/Servidor \(IP\):\s*([\d.]+)/);
    const hostMatch = txt.match(/Nodo \(hostname\):\s*(\S+)/);
    const ip   = ipMatch   ? ipMatch[1]   : '?';
    const host = hostMatch ? hostMatch[1] : '?';

    const isN1 = ip === '10.10.10.11' || host === 'apache1';
    const isN2 = ip === '10.10.10.22' || host === 'apache2';
    if (isN1) reqCounts.apache1++;
    else if (isN2) reqCounts.apache2++;

    appendLog(ts, host, ip, isN1 ? 'n1' : (isN2 ? 'n2' : ''));
  } catch(e) {
    clearTimeout(tid);
    reqCounts.errors++;
    appendLog(ts, 'ERROR', e.name === 'AbortError' ? 'timeout' : e.message, 'err');
  }
  updateDistBar();
}

async function startBurst() {
  for (let i = 0; i < 10; i++) {
    await doRequest();
    await new Promise(r => setTimeout(r, 300));
  }
}

function appendLog(ts, host, ip, cls) {
  const log = document.getElementById('req-log');
  if (log.querySelector('span[style]')) log.innerHTML = '';
  const div = document.createElement('div');
  div.className = 'entry';
  div.innerHTML = `<span class="ts">[${ts}]</span> → <span class="node ${cls}">${host}</span> (${ip})`;
  log.prepend(div);
  if (log.children.length > 60) log.lastChild?.remove();
}

function clearLog() {
  reqCounts = { apache1: 0, apache2: 0, errors: 0 };
  document.getElementById('req-log').innerHTML = '<span style="color:#484f58">— Log limpiado</span>';
  document.getElementById('dist-bar').innerHTML = '<div class="dist-seg seg-empty">Sin datos</div>';
  document.getElementById('dist-label').textContent = 'Sin datos todavía — pulsa "Prueba de balanceo"';
}

function updateDistBar() {
  const total = reqCounts.apache1 + reqCounts.apache2 + reqCounts.errors;
  if (total === 0) return;
  const p1 = Math.round((reqCounts.apache1 / total) * 100);
  const p2 = Math.round((reqCounts.apache2 / total) * 100);
  const pe = 100 - p1 - p2;

  let html = '';
  if (p1 > 0) html += `<div class="dist-seg seg-apache1" style="width:${p1}%">${p1}%</div>`;
  if (p2 > 0) html += `<div class="dist-seg seg-apache2" style="width:${p2}%">${p2}%</div>`;
  if (pe > 0) html += `<div class="dist-seg" style="width:${pe}%;background:#f85149">${pe}%</div>`;

  document.getElementById('dist-bar').innerHTML = html;
  document.getElementById('dist-label').textContent =
    `APACHE1: ${reqCounts.apache1} req  ·  APACHE2: ${reqCounts.apache2} req` +
    (reqCounts.errors ? `  ·  Errores: ${reqCounts.errors}` : '') +
    `  ·  Total: ${total}`;
}

// ---------------------------------------------------------------------------
// AUTO-REFRESH
// ---------------------------------------------------------------------------
function toggleAuto() {
  const on = document.getElementById('auto-refresh').checked;
  if (on) autoTimer = setInterval(fetchAll, 5000);
  else   { clearInterval(autoTimer); autoTimer = null; }
}

// Inicio
fetchAll();
autoTimer = setInterval(fetchAll, 5000);
</script>
</body>
</html>
