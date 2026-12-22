'use strict';
// Windows 真機實測的工具箱（只在 GitHub 的 Windows 雲端電腦上跑，見 .github/workflows/win-e2e.yml）。
//   node e2e.cjs prep     --kit <資料夾> --out <結果資料夾> [--gb 4] [--small 40000]   在使用者資料夾塞大量資料，模擬做過很多片的學員
//   node e2e.cjs snapshot --kit <資料夾> --out <檔案> [--compare <prep 產生的 manifest>]  記錄資料夾現況，並跟 prep 當時比對資料還在不在
//   node e2e.cjs run      --exe <程式> --label <名稱> --out <資料夾> --kit <資料夾> [...]  開程式、量「從啟動到離開『正在檢查』」要幾秒
// run 的選項：--timeout 秒(預設 900)、--linger 毫秒(離開後多看幾秒，預設 4000)、--kill-when stage|backup（看到整包複製的暫存／備份資料夾就強制殺掉）、
//   --kill-delay 毫秒(預設 6000)、--second-click-when stage（偵測到整包複製中，再點一次程式）、--keep（量完不關程式）、--shot <screenshot.ps1 路徑>
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawn, spawnSync } = require('node:child_process');

function arg(name, def) {
  const i = process.argv.indexOf('--' + name);
  if (i < 0) return def;
  const v = process.argv[i + 1];
  return v === undefined || v.startsWith('--') ? true : v;
}
const sleep = ms => new Promise(r => setTimeout(r, ms));
const now = () => new Date().toISOString();
const exists = p => { try { fs.lstatSync(p); return true; } catch { return false; } };

// ---------- 資料夾統計 ----------
function treeStats(dir) {
  let files = 0, bytes = 0;
  const stack = [dir];
  while (stack.length) {
    const d = stack.pop();
    let ents;
    try { ents = fs.readdirSync(d, { withFileTypes: true }); } catch { continue; }
    for (const e of ents) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) stack.push(p);
      else if (e.isFile()) { files++; try { bytes += fs.statSync(p).size; } catch { /* 讀不到就略過 */ } }
    }
  }
  return { files, bytes };
}
// 大檔不整個讀：只看頭尾各 1MB 的指紋，足以看出有沒有被換掉或截短
function fingerprint(file) {
  const st = fs.statSync(file);
  const h = crypto.createHash('sha256'), fd = fs.openSync(file, 'r');
  try {
    const buf = Buffer.alloc(1 << 20);
    let n = fs.readSync(fd, buf, 0, buf.length, 0); h.update(buf.subarray(0, n));
    if (st.size > buf.length) { n = fs.readSync(fd, buf, 0, buf.length, Math.max(0, st.size - buf.length)); h.update(buf.subarray(0, n)); }
  } finally { fs.closeSync(fd); }
  return { size: st.size, sha: h.digest('hex').slice(0, 16) };
}
const GROUPS = ['output', 'data', '.venv', 'bgm'];
function collect(kit) {
  const groups = {};
  for (const g of GROUPS) groups[g] = exists(path.join(kit, g)) ? treeStats(path.join(kit, g)) : null;
  const canaries = {};
  const outDir = path.join(kit, 'output');
  if (exists(outDir)) for (const f of fs.readdirSync(outDir)) { try { canaries['output/' + f] = fingerprint(path.join(outDir, f)); } catch { canaries['output/' + f] = null; } }
  let config = null;
  try { config = fs.readFileSync(path.join(kit, 'config.json'), 'utf8'); } catch { /* 沒有 */ }
  return { groups, canaries, config };
}

// ---------- prep：製造髒資料夾 ----------
function writeBig(file, bytes, seed) {
  const chunk = crypto.randomBytes(8 << 20);
  chunk.writeUInt32LE(seed, 0);
  const fd = fs.openSync(file, 'w');
  try { for (let w = 0; w < bytes; w += chunk.length) fs.writeSync(fd, chunk, 0, Math.min(chunk.length, bytes - w)); } finally { fs.closeSync(fd); }
}
function prep() {
  const kit = arg('kit'), outDir = arg('out');
  let gb = Number(arg('gb', 4)), small = Number(arg('small', 40000));
  fs.mkdirSync(outDir, { recursive: true });
  const free = (() => { try { const s = fs.statfsSync(path.dirname(kit)); return Number(s.bavail) * Number(s.bsize); } catch { return null; } })();
  const log = [];
  const say = m => { const l = `[${now()}] ${m}`; console.log(l); log.push(l); };
  say(`硬碟剩餘空間：${free == null ? '不明' : (free / 2 ** 30).toFixed(1) + ' GB'}；要塞 ${gb} GB 假影片 + ${small} 個小檔`);
  // 整包複製會讓空間用量變兩倍，所以太緊就縮小
  if (free != null && free < (gb * 2.2 + 6) * 2 ** 30) { gb = Math.max(1, Math.floor((free / 2 ** 30 - 6) / 2.2)); say(`空間不夠，縮成 ${gb} GB`); }
  if (!exists(kit)) throw new Error('使用者資料夾不存在，應該先開一次程式：' + kit);
  const t0 = Date.now();
  // output：幾支做好的影片
  fs.mkdirSync(path.join(kit, 'output'), { recursive: true });
  const nBig = Math.max(1, Math.round(gb));
  for (let i = 0; i < nBig; i++) writeBig(path.join(kit, 'output', `做好的影片_${String(i + 1).padStart(2, '0')}.mp4`), Math.floor((gb / nBig) * 2 ** 30), i + 1);
  say(`假影片寫完（${nBig} 支）`);
  // data：下載來的素材
  fs.mkdirSync(path.join(kit, 'data', 'downloads'), { recursive: true });
  for (let i = 0; i < 30; i++) writeBig(path.join(kit, 'data', 'downloads', `素材_${i}.mp4`), 8 << 20, 100 + i);
  fs.mkdirSync(path.join(kit, 'bgm'), { recursive: true });
  writeBig(path.join(kit, 'bgm', 'test.mp3'), 1 << 20, 999);
  fs.writeFileSync(path.join(kit, 'config.json'), JSON.stringify({ canary: 'keep-me-' + crypto.randomBytes(4).toString('hex') }));
  // .venv：先建一個真的（有 python.exe、pip、真套件），再灌幾萬個小檔把它撐成真實學員的規模
  const venv = path.join(kit, '.venv');
  let r = spawnSync('python', ['-m', 'venv', venv], { encoding: 'utf8', timeout: 180000 });
  say('python -m venv 結束碼 ' + r.status + (r.status ? '：' + (r.stderr || r.error) : ''));
  const py = path.join(venv, 'Scripts', 'python.exe');
  if (exists(py)) {
    r = spawnSync(py, ['-m', 'pip', 'install', '--disable-pip-version-check', '-q', 'pillow', 'numpy'], { encoding: 'utf8', timeout: 600000 });
    say('pip install pillow numpy 結束碼 ' + r.status + (r.status ? '：' + String(r.stderr).slice(-300) : ''));
  }
  const sp = path.join(venv, 'Lib', 'site-packages', '_fake_pkgs');
  const body = Buffer.from('# 假的套件檔\n' + 'x = 1\n'.repeat(300));
  for (let i = 0; i < small; i++) {
    const d = path.join(sp, 'pkg_' + (i % 400));
    if (i < 400) fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(d, 'mod_' + i + '.py'), body);
  }
  say(`小檔寫完（${small} 個）`);
  const manifest = collect(kit);
  manifest.prep = { gb, small, seconds: Math.round((Date.now() - t0) / 1000), at: now() };
  fs.writeFileSync(path.join(outDir, 'dirty-manifest.json'), JSON.stringify(manifest, null, 2));
  fs.writeFileSync(path.join(outDir, 'prep.log'), log.join('\n'));
  say('髒資料夾統計：' + JSON.stringify(manifest.groups));
}

// ---------- snapshot：資料夾現況＋跟 prep 比對 ----------
function listing(kit) {
  const parent = path.dirname(kit), base = path.basename(kit);
  const out = { siblings: [], top: [] };
  for (const n of fs.readdirSync(parent)) if (n === base || n.startsWith(base + '.')) out.siblings.push(n);
  for (const e of fs.readdirSync(kit, { withFileTypes: true })) {
    const p = path.join(kit, e.name);
    let size = null; try { size = e.isFile() ? fs.statSync(p).size : undefined; } catch { /* */ }
    out.top.push(e.name + (e.isDirectory() ? '/' : '') + (size != null ? ` (${size} B)` : ''));
  }
  for (const f of ['VERSION', '.shell_stamp']) { try { out[f] = fs.readFileSync(path.join(kit, f), 'utf8').trim(); } catch { out[f] = null; } }
  return out;
}
function snapshot() {
  const kit = arg('kit'), outFile = arg('out'), cmp = arg('compare');
  const snap = { at: now(), kit, ...(exists(kit) ? listing(kit) : { missing: true }) };
  if (exists(kit)) Object.assign(snap, collect(kit));
  if (cmp && exists(cmp) && exists(kit)) {
    const base = JSON.parse(fs.readFileSync(cmp, 'utf8')), diffs = [];
    for (const g of GROUPS) {
      const a = base.groups[g], b = snap.groups[g];
      if (JSON.stringify(a) !== JSON.stringify(b)) diffs.push(`${g}：原本 ${JSON.stringify(a)} → 現在 ${JSON.stringify(b)}`);
    }
    for (const [k, v] of Object.entries(base.canaries)) if (JSON.stringify(v) !== JSON.stringify(snap.canaries[k])) diffs.push(`${k}：指紋不同或不見了`);
    if (base.config !== snap.config) diffs.push('config.json 內容變了或不見了');
    snap.dataIntact = diffs.length === 0; snap.dataDiffs = diffs;
  }
  if (exists(kit)) { try { snap.shellLogTail = fs.readFileSync(path.join(kit, 'shell.log'), 'utf8').slice(-4000); } catch { snap.shellLogTail = null; } }
  fs.mkdirSync(path.dirname(outFile), { recursive: true });
  fs.writeFileSync(outFile, JSON.stringify(snap, null, 2));
  console.log(`[${now()}] snapshot ${path.basename(outFile)}：兄弟資料夾 ${JSON.stringify(snap.siblings)}；VERSION=${snap.VERSION}；資料完整=${snap.dataIntact}`);
  if (snap.dataDiffs && snap.dataDiffs.length) console.log(snap.dataDiffs.join('\n'));
}

// ---------- run：開程式、量時間 ----------
function tasklistStatus(pid) {
  const r = spawnSync('tasklist', ['/FI', 'PID eq ' + pid, '/V', '/FO', 'CSV', '/NH'], { encoding: 'utf8', timeout: 8000 });
  const line = String(r.stdout || '').trim().split(/\r?\n/)[0] || '';
  if (!line || /^INFO|^資訊/.test(line)) return 'gone';
  const cols = line.replace(/^"|"$/g, '').split('","');
  return cols[5] || '?';      // 狀態欄：Running／Not Responding（未回應）
}
function countProcs(imageName) {
  const r = spawnSync('tasklist', ['/FI', 'IMAGENAME eq ' + imageName, '/FO', 'CSV', '/NH'], { encoding: 'utf8', timeout: 8000 });
  return String(r.stdout || '').split(/\r?\n/).filter(l => l.startsWith('"')).length;
}
function killTree(pid) { return spawnSync('taskkill', ['/F', '/T', '/PID', String(pid)], { encoding: 'utf8', timeout: 20000 }); }
function screenshot(ps1, file) {
  if (!ps1) return Promise.resolve(false);
  return new Promise(res => {
    const p = spawn('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ps1, '-Path', file], { stdio: 'ignore' });
    const to = setTimeout(() => { try { p.kill(); } catch { /* */ } res(false); }, 30000);
    p.on('close', () => { clearTimeout(to); res(exists(file)); });
  });
}

async function run() {
  const exe = arg('exe'), label = arg('label'), outDir = arg('out'), kit = arg('kit');
  const timeout = Number(arg('timeout', 900)) * 1000, linger = Number(arg('linger', 4000));
  const killWhen = arg('kill-when', null), killDelay = Number(arg('kill-delay', 6000));
  const secondWhen = arg('second-click-when', null), keep = !!arg('keep', false), ps1 = arg('shot', null);
  const port = 9333, stage = kit + '.shell-stage', backup = kit + '.shell-backup';
  fs.mkdirSync(outDir, { recursive: true });
  const events = [], samples = [];
  const T0 = Date.now(), t = () => Date.now() - T0;
  const ev = m => { events.push({ t: t(), m }); console.log(`[+${(t() / 1000).toFixed(1)}s] ${m}`); };

  // --keep 要讓程式在量完後繼續開著：Windows 上 node 結束時會連帶關掉自己開的子程式，所以要「脫離」
  const child = spawn(exe, ['--remote-debugging-port=' + port], { stdio: 'ignore', windowsHide: false, detached: keep });
  let exited = null;
  child.on('exit', (code, sig) => { exited = { t: t(), code, sig }; ev('程式結束 code=' + code + ' sig=' + sig); });
  ev(`已啟動 ${path.basename(exe)} pid=${child.pid}`);
  // 另開一個小程式盯著「視窗真的看得到」的時間點（學員看到的是視窗）
  let msToWindow = null, windowTitle = null;
  if (process.platform === 'win32') {
    const w = spawn('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(__dirname, 'window-watch.ps1'), '-Seconds', String(Math.round(timeout / 1000))], { stdio: ['ignore', 'pipe', 'ignore'] });
    w.stdout.on('data', d => { const m = /VISIBLE\|(.*)/.exec(String(d)); if (m && msToWindow == null) { msToWindow = t(); windowTitle = m[1].trim(); ev('視窗出現了（看得到）：' + windowTitle); } });
    process.on('exit', () => { try { w.kill(); } catch { /* */ } });
  }

  // CDP：連到視窗頁面，讀畫面上「正在檢查…」之類的標題
  let ws = null, wsId = 0; const waiting = new Map(); let target = null;
  const cdp = (method, params, ms = 2500) => new Promise((resolve, reject) => {
    if (!ws || ws.readyState !== 1) return reject(new Error('no-ws'));
    const id = ++wsId; const to = setTimeout(() => { waiting.delete(id); reject(new Error('timeout')); }, ms);
    waiting.set(id, v => { clearTimeout(to); resolve(v); });
    ws.send(JSON.stringify({ id, method, params }));
  });
  async function connect() {
    const r = await fetch(`http://127.0.0.1:${port}/json`, { signal: AbortSignal.timeout(1200) });
    const pages = (await r.json()).filter(p => p.type === 'page');
    if (!pages.length) throw new Error('no-page');
    const p = pages[0];
    if (ws && target === p.id && ws.readyState === 1) return;
    try { ws && ws.close(); } catch { /* */ }
    target = p.id;
    ws = new WebSocket(p.webSocketDebuggerUrl);
    ws.onmessage = m => { const d = JSON.parse(m.data); if (d.id && waiting.has(d.id)) { waiting.get(d.id)(d); waiting.delete(d.id); } };
    await new Promise((res, rej) => { ws.onopen = res; ws.onerror = () => rej(new Error('ws-error')); setTimeout(() => rej(new Error('ws-timeout')), 2500); });
  }
  const readPage = async () => {
    await connect();
    const r = await cdp('Runtime.evaluate', { expression: `JSON.stringify({t:(document.getElementById('t')||{}).textContent||null,d:((document.getElementById('d')||{}).textContent||'').slice(0,90),href:(location.origin+location.pathname).slice(-40),doc:document.title})`, returnByValue: true });
    return JSON.parse(r.result.result.value);
  };

  const state = { firstResponse: null, left: null, finalTitle: null, killedAt: null, secondClick: null, result: null };
  let shotN = 0, lastKey = '', lastStatusPoll = 0, rowStatus = '?', condSince = { stage: null, backup: null }, secondDone = false, lastKeep = 0;
  const waitingTitles = new Set(['', null, '正在準備…', '正在檢查…']);
  const imageName = path.basename(exe);

  while (t() < timeout) {
    await sleep(250);
    if (exited && !state.result) { state.result = 'process-exited'; break; }
    const hasStage = exists(stage), hasBackup = exists(backup);
    if (hasStage && !condSince.stage) { condSince.stage = t(); ev('偵測到整包複製的暫存資料夾 .shell-stage（舊做法在複製整個資料夾）'); }
    if (hasBackup && !condSince.backup) { condSince.backup = t(); ev('偵測到整包備份資料夾 .shell-backup（舊做法已進入切換／刪除階段）'); }
    // 整包複製中，視窗沒回應時的畫面：20 秒、之後每 3 分鐘各截一張（看學員實際看到什麼）
    if (ps1 && condSince.stage && !state.left && t() - condSince.stage >= 20000 + shotN * 180000) {
      shotN++; screenshot(ps1, path.join(outDir, `${label}_copying-${shotN}.png`));
      ev(`截圖：整包複製中第 ${shotN} 張（程式狀態：${rowStatus}）`);
    }
    if (t() - lastStatusPoll > 2000) { lastStatusPoll = t(); rowStatus = tasklistStatus(child.pid); }

    let page = null;
    try { page = await readPage(); } catch { page = null; }
    if (page && state.firstResponse == null) { state.firstResponse = t(); ev('視窗第一次有回應，畫面標題：' + (page.t || page.doc)); if (ps1) screenshot(ps1, path.join(outDir, label + '_first-response.png')); }
    if (page) state.finalTitle = page.t || ('(已載入頁面 ' + page.href + ')');
    const key = JSON.stringify([page && page.t, page && page.href, hasStage, hasBackup, rowStatus]);
    if (key !== lastKey || t() - lastKeep > 5000) {
      lastKey = key; lastKeep = t();
      samples.push({ t: t(), title: page ? page.t : '(沒回應)', detail: page ? page.d : '', href: page ? page.href : '', stage: hasStage, backup: hasBackup, process: rowStatus });
    }
    if (page && !waitingTitles.has(page.t) && state.left == null) {
      state.left = t(); ev(`離開「正在檢查」→「${page.t || page.href}」`);
      if (ps1) screenshot(ps1, path.join(outDir, label + '_left-checking.png'));
      try { const s = await cdp('Page.captureScreenshot', { format: 'png' }, 8000); fs.writeFileSync(path.join(outDir, label + '_window.png'), Buffer.from(s.result.data, 'base64')); } catch { /* 擷取失敗就算了 */ }
    }
    if ((secondWhen === 'stage' && condSince.stage && t() - condSince.stage > 3000 || secondWhen === 'early' && t() > 1500) && !secondDone) {
      secondDone = true;
      const before = countProcs(imageName);
      const p2 = spawn(exe, [], { stdio: 'ignore' }); let p2exit = null; p2.on('exit', c => { p2exit = t(); });
      await sleep(8000);
      const after = countProcs(imageName);
      state.secondClick = { at: t(), processesBefore: before, processesAfter: after, secondProcessExitedAt: p2exit, mainStatus: tasklistStatus(child.pid) };
      ev('複製途中再點一次程式：' + JSON.stringify(state.secondClick));
      if (!p2exit) killTree(p2.pid);
    }
    const target1 = killWhen === 'stage' ? condSince.stage : killWhen === 'backup' ? condSince.backup : null;
    if (killWhen && target1 && t() - target1 >= killDelay) {
      if (ps1) await screenshot(ps1, path.join(outDir, label + '_before-kill.png'));
      state.killedAt = t(); ev(`依實驗設定強制殺掉程式（模擬學員等不及關掉／關機），狀態：stage=${hasStage} backup=${hasBackup}`);
      killTree(child.pid); state.result = 'killed-by-test'; break;
    }
    if (state.left != null && t() - state.left >= linger) { state.result = 'left-checking'; break; }
  }
  if (!state.result) { state.result = 'timeout'; ev(`逾時（${timeout / 1000} 秒）仍停在檢查畫面`); }
  if (ps1 && state.result !== 'killed-by-test') await screenshot(ps1, path.join(outDir, label + '_final.png'));
  if (!keep && !exited) { killTree(child.pid); ev('量測結束，關掉程式'); }
  try { ws && ws.close(); } catch { /* */ }
  const result = { label, exe, startedAt: new Date(T0).toISOString(), result: state.result, msToWindowVisible: msToWindow, windowTitle, msToFirstResponse: state.firstResponse, msToLeaveChecking: state.left,
    finalTitle: state.finalTitle, killedAtMs: state.killedAt, secondClick: state.secondClick, exited, events, samples };
  fs.writeFileSync(path.join(outDir, label + '.json'), JSON.stringify(result, null, 2));
  console.log(`[${label}] 結果=${state.result}；視窗出現=${msToWindow == null ? '—' : (msToWindow / 1000).toFixed(1) + 's'}；視窗首次回應=${state.firstResponse == null ? '—' : (state.firstResponse / 1000).toFixed(1) + 's'}；離開檢查=${state.left == null ? '—' : (state.left / 1000).toFixed(1) + 's'}；最後畫面=${state.finalTitle}`);
  // --keep 時程式還開著，node 不能等它結束，直接收工
  if (keep) { child.unref(); process.exit(0); }
}

const cmd = process.argv[2];
Promise.resolve({ prep, snapshot, run }[cmd]?.()).catch(e => { console.error('失敗：' + (e && e.stack || e)); process.exit(1); });
if (!{ prep, snapshot, run }[cmd]) { console.error('用法：e2e.cjs prep|snapshot|run'); process.exit(2); }
