'use strict';
const $ = (id) => document.getElementById(id);
const el = (tag, attrs = {}, ...children) => {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === 'class') node.className = v;
    else if (k.startsWith('on')) node.addEventListener(k.slice(2), v);
    else if (v === true) node.setAttribute(k, '');
    else if (v !== false && v != null) node.setAttribute(k, v);
  }
  for (const c of children.flat()) if (c != null && c !== false) node.append(c instanceof Node ? c : document.createTextNode(String(c)));
  return node;
};
const icon = (name) => {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('class', 'icon');
  const use = document.createElementNS('http://www.w3.org/2000/svg', 'use');
  use.setAttribute('href', `#i-${name}`);
  svg.append(use);
  return svg;
};
const mb = (bytes) => `${(Number(bytes || 0) / 1048576).toFixed(1)} MB`;
const asList = (v) => (v == null ? [] : Array.isArray(v) ? v : [v]);
const store = {
  get(k) { try { return localStorage.getItem(k); } catch { return null; } },
  set(k, v) { try { localStorage.setItem(k, v); } catch { /* private mode */ } },
};

// ------------------------------------------------------------------ language and theme

let lang = store.get('eloclone.lang') || (navigator.language || 'en').slice(0, 2);
if (!window.I18N[lang]) lang = 'en';

function t(key, params = {}) {
  const text = window.I18N[lang]?.[key] ?? window.I18N.en[key] ?? key;
  return text.replace(/\{(\w+)\}/g, (_, k) => (params[k] ?? `{${k}}`));
}

function applyI18n() {
  document.documentElement.lang = lang;
  for (const n of document.querySelectorAll('[data-i18n]')) n.textContent = t(n.dataset.i18n);
  for (const n of document.querySelectorAll('[data-i18n-title]')) n.title = t(n.dataset.i18nTitle);
  $('lang').value = lang;
  const active = document.querySelector('.tab.active b');
  $('page-title').textContent = active ? active.textContent : 'ELO Clone to Test';
  // Dynamic parts are rebuilt in the new language.
  renderSystems('ex'); renderSystems('im');
  if (analysis) renderAnalysis();
  if (pkg) renderPackage();
}

$('lang').addEventListener('change', () => { lang = $('lang').value; store.set('eloclone.lang', lang); applyI18n(); });

const savedTheme = store.get('eloclone.theme');
if (savedTheme) document.documentElement.dataset.theme = savedTheme;
$('theme').addEventListener('click', () => {
  const dark = document.documentElement.dataset.theme === 'dark' || (!document.documentElement.dataset.theme && matchMedia('(prefers-color-scheme: dark)').matches);
  document.documentElement.dataset.theme = dark ? 'light' : 'dark';
  store.set('eloclone.theme', document.documentElement.dataset.theme);
});

// ------------------------------------------------------------------ helpers

async function api(path, body) {
  const options = body === undefined ? {} : { method: 'POST', headers: { 'content-type': 'application/json', 'x-eloclone': '1' }, body: JSON.stringify(body) };
  const res = await fetch(path, options);
  const data = await res.json().catch(() => ({ error: `HTTP ${res.status}` }));
  if (!res.ok || data.error) throw new Error(data.error || `HTTP ${res.status}`);
  return data;
}

function busy(button, promise) {
  button.disabled = true;
  return promise.finally(() => { button.disabled = false; });
}

function notify(target, text, kind = 'hint') {
  target.className = kind;
  target.textContent = text;
}

// ------------------------------------------------------------------ navigation

for (const tab of document.querySelectorAll('.tab')) {
  tab.addEventListener('click', () => {
    for (const x of document.querySelectorAll('.tab')) x.classList.toggle('active', x === tab);
    for (const p of document.querySelectorAll('.panel')) p.classList.toggle('active', p.id === tab.dataset.tab);
    $('page-title').textContent = tab.querySelector('b').textContent;
    store.set('eloclone.tab', tab.dataset.tab);
    onTab[tab.dataset.tab]?.();
  });
}
const onTab = {};

// ------------------------------------------------------------------ database forms

function dbForm(container, prefix) {
  const field = (name, key, input) => el('label', { 'data-field': name }, el('span', { 'data-i18n': key }, t(key)), input);
  const engine = el('select', { id: `${prefix}-engine` }, el('option', { value: 'postgresql' }, 'PostgreSQL'), el('option', { value: 'sqlserver' }, 'Microsoft SQL Server'));
  container.append(
    field('engine', 'conn.engine', engine),
    field('host', 'conn.host', el('input', { id: `${prefix}-host`, placeholder: 'localhost' })),
    field('port', 'conn.port', el('input', { id: `${prefix}-port`, placeholder: '5432', inputmode: 'numeric' })),
    field('instance', 'conn.instance', el('input', { id: `${prefix}-instance`, placeholder: 'SQLEXPRESS' })),
    field('user', 'conn.user', el('input', { id: `${prefix}-user`, placeholder: 'elodb', autocomplete: 'off' })),
    field('password', 'conn.password', el('input', { id: `${prefix}-password`, type: 'password', autocomplete: 'new-password' })),
    field('container', 'conn.pgContainer', el('input', { id: `${prefix}-container`, placeholder: 'elotest-postgres' })),
    field('postgresBin', 'conn.pgBin', el('input', { id: `${prefix}-postgresBin`, placeholder: 'C:\\Program Files\\PostgreSQL\\17\\bin' })),
    field('serverDir', 'conn.serverDir', el('input', { id: `${prefix}-serverDir` })),
    field('localDir', 'conn.localDir', el('input', { id: `${prefix}-localDir`, placeholder: '\\\\server\\D$\\Backup' })),
  );
  const sync = () => {
    const pg = engine.value === 'postgresql';
    for (const name of ['postgresBin', 'container']) container.querySelector(`[data-field=${name}]`).hidden = !pg;
    for (const name of ['instance', 'serverDir', 'localDir']) container.querySelector(`[data-field=${name}]`).hidden = pg;
  };
  engine.addEventListener('change', sync);
  sync();
  return {
    get() {
      const v = (n) => $(`${prefix}-${n}`).value.trim();
      return { engine: v('engine'), host: v('host') || 'localhost', port: Number(v('port')) || 0, instance: v('instance'), user: v('user'), password: $(`${prefix}-password`).value, postgresBin: v('postgresBin'), container: v('container') };
    },
    exchange() { return { serverDir: $(`${prefix}-serverDir`).value.trim(), localDir: $(`${prefix}-localDir`).value.trim() }; },
    set(values) {
      for (const [k, v] of Object.entries(values)) if (v != null && $(`${prefix}-${k}`)) $(`${prefix}-${k}`).value = v;
      sync();
    },
    lock(value) { engine.value = value; engine.disabled = true; sync(); },
  };
}

const source = dbForm($('ex-db'), 'exdb');
const target = dbForm($('im-db'), 'imdb');

// ------------------------------------------------------------------ system picker (source and target)

let machines = null;
const chosen = { ex: null, im: null };
const typeIcon = { local: 'monitor', hyperv: 'server', virtualbox: 'cube', docker: 'box', remote: 'globe', manual: 'pen' };

async function loadMachines() {
  try { machines = await api('/api/machines', {}); }
  catch (err) { machines = { machines: [], error: err.message }; }
  renderSystems('ex'); renderSystems('im');
}

function stateBadge(m) {
  if (m.state === 'Running') return el('span', { class: 'badge on' }, t('sys.running'));
  if (m.state === 'unavailable') return el('span', { class: 'badge na' }, t('sys.unavailable'));
  return el('span', { class: 'badge off' }, t('sys.off'));
}

function renderSystems(role) {
  const box = $(`${role}-sys`);
  if (!box) return;
  if (!machines) { box.replaceChildren(el('p', { class: 'hint' }, t('common.working'))); return; }
  const cards = [];
  for (const m of asList(machines.machines)) {
    const id = m.id;
    const isSel = chosen[role] === id;
    const sub = [t(`sys.${m.type}`), m.ip, m.version, m.containers ? `${m.containers}` : '', m.own ? t('sys.own') : ''].filter(Boolean).join(' · ');
    const actions = [];
    if (m.canStart) actions.push(el('button', { class: 'small', onclick: (e) => machineState(e.currentTarget, m, 'start') }, icon('play'), t('sys.start')));
    if (m.canStop) actions.push(el('button', { class: 'small ghost', onclick: (e) => machineState(e.currentTarget, m, 'stop') }, icon('stop'), t('sys.stop')));
    const usable = m.state !== 'unavailable' && !(m.type === 'local' && !m.eloRoot);
    if (usable) actions.push(el('button', { class: isSel ? 'small primary' : 'small', onclick: (e) => useSystem(e.currentTarget, role, m) }, icon('link'), isSel ? t('sys.used') : t('sys.use')));
    cards.push(el('div', { class: `sys${isSel ? ' selected' : ''}` },
      el('div', { class: 'sys-head' }, icon(typeIcon[m.type] || 'server'), el('div', {}, el('b', {}, m.name || t(`sys.${m.type}`)), el('small', {}, sub)), stateBadge(m)),
      m.note ? el('div', { class: 'sys-note' }, m.note) : null,
      actions.length ? el('div', { class: 'sys-actions' }, actions) : null));
  }
  // Any server by name or address, e.g. a Hyper-V machine without Hyper-V rights or a remote ELO server.
  const host = el('input', { placeholder: t('sys.remoteHost'), id: `${role}-remote-host`, value: store.get(`eloclone.${role}.host`) || '' });
  const user = el('input', { placeholder: t('sys.winUser'), id: `${role}-remote-user`, value: store.get(`eloclone.${role}.user`) || '' });
  const pw = el('input', { placeholder: t('sys.winPassword'), type: 'password', id: `${role}-remote-pw` });
  cards.push(el('div', { class: `sys${chosen[role] === 'remote' ? ' selected' : ''}` },
    el('div', { class: 'sys-head' }, icon('globe'), el('div', {}, el('b', {}, t('sys.remote')), el('small', {}, 'Windows · \\\\host\\C$\\ELO'))),
    host, user, pw,
    el('div', { class: 'sys-actions' }, el('button', { class: 'small', onclick: (e) => {
      store.set(`eloclone.${role}.host`, host.value.trim()); store.set(`eloclone.${role}.user`, user.value.trim());
      useSystem(e.currentTarget, role, { id: 'remote', type: 'remote', name: host.value.trim(), host: host.value.trim(), credential: { user: user.value.trim(), password: pw.value } });
    } }, icon('plug'), t('sys.connect')))));
  cards.push(el('div', { class: `sys${chosen[role] === 'manual' ? ' selected' : ''}` },
    el('div', { class: 'sys-head' }, icon('pen'), el('div', {}, el('b', {}, t('sys.manual')), el('small', {}, `${t('conn.ixUrl')} · ${t('conn.engine')}`))),
    el('div', { class: 'sys-actions' }, el('button', { class: 'small', onclick: () => { chosen[role] = 'manual'; renderSystems(role); $(role === 'ex' ? 'ex-eloRoot' : 'imdb-host').focus(); } }, icon('pen'), t('sys.use')))));
  box.replaceChildren(...cards);
}

async function machineState(button, m, action) {
  await busy(button, (async () => {
    try { machines = await api('/api/machines/state', { type: m.type, name: m.name, action }); renderSystems('ex'); renderSystems('im'); }
    catch (err) { notify($('ex-sys-info'), err.message, 'error'); notify($('im-sys-info'), err.message, 'error'); }
  })());
}

async function useSystem(button, role, m) {
  await busy(button, (async () => {
    const info = $(`${role}-sys-info`);
    try {
      notify(info, t('common.working'));
      const r = await api('/api/machines/resolve', { type: m.type, name: m.name, host: m.host || m.ip || '', ip: m.ip || '', eloRoot: m.eloRoot || '', credential: m.credential || null });
      chosen[role] = m.id;
      renderSystems(role);
      if (role === 'ex') fillSource(r); else fillTarget(r);
      const details = [r.eloRoot, r.ixUrl, r.db ? `${r.db.engine}://${r.db.host}:${r.db.port}` : ''].filter(Boolean).join(' · ');
      notify(info, [t('sys.resolved', { name: r.name || m.name, details }), ...asList(r.notes)].join(' — '), asList(r.notes).length ? 'warn' : 'ok');
    } catch (err) { notify(info, err.message, 'error'); }
  })());
}

function fillSource(r) {
  if (r.eloRoot) $('ex-eloRoot').value = r.eloRoot;
  if (r.ixUrl) $('ex-ix').value = r.ixUrl;
  if (r.db) source.set({ engine: r.db.engine, host: r.db.host, port: r.db.port || '', instance: r.db.instance || '', user: r.db.user || '', password: r.db.password || '', postgresBin: r.db.postgresBin || '', container: r.db.container || '' });
  installation = { repositories: asList(r.repositories), pathMap: r.pathMap || {}, container: r.container || '' };
  $('ex-repository').replaceChildren(...installation.repositories.map((x, i) => el('option', { value: i }, `${x.repository} (${x.engine || 'postgresql'}, ${x.repositoryDb})`)));
  const repo = installation.repositories[0];
  if (repo) {
    $('ex-repoDb').value = repo.repositoryDb; $('ex-amDb').value = repo.accessManagerDb || 'eloam';
    $('ex-name').value = `${repo.repository}-${new Date().toISOString().slice(0, 10).replaceAll('-', '')}`;
  }
}

function fillTarget(r) {
  if (r.db) target.set({ engine: r.db.engine, host: r.db.host, port: r.db.port || '', instance: r.db.instance || '', user: r.db.user || '', password: r.db.password || '', postgresBin: r.db.postgresBin || '', container: r.db.container || '' });
  $('im-eloRoot').value = r.eloRoot || '';
  $('im-container').value = r.container || '';
  if (r.ixUrl) { $('im-ix').value = r.ixUrl; $('ve-ix').value = r.ixUrl; }
  targetDocker = r.instance || '';
  if (r.type === 'docker') { $('im-keepInstall').checked = true; $('im-replace').checked = true; }
  const repo = asList(r.repositories)[0];
  if (repo) { $('ve-dstRepo').value = repo.repositoryDb; $('ve-dstAm').value = repo.accessManagerDb || 'eloam'; }
}

for (const b of document.querySelectorAll('[data-refresh]')) b.addEventListener('click', (e) => busy(e.currentTarget, loadMachines()));

// ------------------------------------------------------------------ export

let installation = null;
let analysis = null;

$('ex-detect').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const inst = await api('/api/detect', { eloRoot: $('ex-eloRoot').value.trim() });
    const share = /^\\\\([^\\]+)\\/.exec($('ex-eloRoot').value.trim());
    const repos = asList(inst.repositories);
    if (!repos.length) throw new Error('config\\ix-*: 0');
    const r = repos[0];
    const host = share && ['localhost', '127.0.0.1', '.'].includes(String(r.host).toLowerCase()) ? share[1] : r.host;
    fillSource({ eloRoot: $('ex-eloRoot').value.trim(), repositories: repos, pathMap: inst.pathMap, db: { engine: r.engine, host, port: r.port, instance: r.sqlInstance, user: r.user, postgresBin: inst.postgresBin } });
    notify($('ex-dbinfo'), t('conn.dbPwdHint'));
  } catch (err) { notify($('ex-dbinfo'), err.message, 'error'); }
})()));

$('ex-repository').addEventListener('change', () => {
  const r = asList(installation?.repositories)[Number($('ex-repository').value) || 0];
  if (r) { $('ex-repoDb').value = r.repositoryDb; $('ex-amDb').value = r.accessManagerDb || 'eloam'; }
});

$('ex-test').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const r = await api('/api/db/test', source.get());
    notify($('ex-dbinfo'), `${t('conn.ok')}: ${r.version} · ${asList(r.databases).join(', ')}`, 'ok');
  } catch (err) { notify($('ex-dbinfo'), err.message, 'error'); }
})()));

function selectedRoots() { return [...document.querySelectorAll('#ex-folders input:checked')].map((i) => i.value); }

function analyze(button, roots) {
  return busy(button, (async () => {
    try {
      notify($('ex-dbinfo'), t('common.working'));
      analysis = await api('/api/source/analyze', { source: source.get(), repositoryDb: $('ex-repoDb').value.trim(), accessManagerDb: $('ex-amDb').value.trim(), roots });
      renderAnalysis();
      notify($('ex-dbinfo'), '', 'hint');
    } catch (err) { notify($('ex-dbinfo'), err.message, 'error'); }
  })());
}
$('ex-analyze').addEventListener('click', (e) => analyze(e.currentTarget, []));
$('ex-reanalyze').addEventListener('click', (e) => analyze(e.currentTarget, selectedRoots()));

function renderAnalysis() {
  const roots = asList(analysis.roots);
  $('ex-folders').replaceChildren(...asList(analysis.folders).map((f) => el('label', { class: 'chip' },
    el('input', { type: 'checkbox', value: f.guid, checked: roots.includes(f.guid) }), el('span', {}, f.name), f.system ? el('span', { class: 'tag' }, t('ex.system')) : null)));
  $('ex-paths').replaceChildren(
    el('tr', {}, el('th', {}, t('ex.path')), el('th', {}, t('ex.serverFolder')), el('th', {}, t('ex.total')), el('th', {}, t('ex.copied')), el('th', {}, t('ex.client'))),
    ...asList(analysis.paths).map((p) => el('tr', {},
      el('td', {}, p.name), el('td', {}, el('code', {}, p.fullpath)), el('td', { class: 'num' }, `${p.totalFiles} · ${mb(p.totalBytes)}`),
      el('td', { class: 'num strong' }, `${p.systemFiles} · ${mb(p.systemBytes)}`), el('td', { class: 'num' }, `${p.totalFiles - p.systemFiles}`))));
  const u = analysis.users;
  $('ex-users').textContent = t('ex.users', { users: u.users, groups: u.groups, mails: u.withEmail });
  $('ex-analysis').classList.remove('hidden');
  $('ex-run').classList.remove('hidden');
}

$('ex-start').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const r = asList(installation?.repositories)[Number($('ex-repository').value) || 0];
    const { job } = await api('/api/export', {
      lang, source: source.get(), sqlExchange: source.exchange(), repository: r?.repository || $('ex-repoDb').value.trim(), eloRoot: $('ex-eloRoot').value.trim(),
      repositoryDb: $('ex-repoDb').value.trim(), accessManagerDb: $('ex-amDb').value.trim(), roots: selectedRoots(), pathMap: installation?.pathMap || {},
      docker: { container: installation?.container || '' },
      outputDir: $('ex-outputDir').value.trim(), packageName: $('ex-name').value.trim(), zip: $('ex-zip').checked,
    });
    follow(job, t('job.export'));
  } catch (err) { showJobError(err.message); }
})()));

// ------------------------------------------------------------------ import

let pkg = null;
let targetDocker = '';

$('im-list').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const { packages } = await api('/api/packages', { dir: $('im-dir').value.trim() });
    const items = asList(packages);
    $('im-packages').replaceChildren(...(items.length ? items.map((p) => el('li', {},
      el('button', { class: 'link', onclick: () => { $('im-path').value = p.path; $('im-open').click(); } }, p.name),
      ` · ${p.modified}`, p.repository ? ` · ${p.repository}, ${p.files}` : '', p.zip ? ` · ${mb(p.bytes)}` : '', p.error ? ` · ${p.error}` : ''))
      : [el('li', {}, t('im.noPackages'))]));
  } catch (err) { $('im-packages').replaceChildren(el('li', { class: 'error' }, err.message)); }
})()));

$('im-open').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try { pkg = await api('/api/package/open', { path: $('im-path').value.trim() }); renderPackage(); }
  catch (err) { $('im-packages').replaceChildren(el('li', { class: 'error' }, err.message)); }
})()));

function renderPackage() {
  const m = pkg.manifest;
  const dbs = asList(m.databases);
  const repo = dbs.find((d) => d.role === 'repository');
  const am = dbs.find((d) => d.role === 'accessManager');
  $('im-summary').replaceChildren(
    el('div', {}, el('strong', {}, m.source.repository), ' · ', t('im.exported', { date: new Date(m.created).toLocaleString(lang), host: m.source.host, engine: m.source.engine })),
    el('div', {}, t('im.dbs', { list: dbs.map((d) => `${d.name} (${mb(d.bytes)})`).join(', '), users: m.users.users, groups: m.users.groups })),
    el('div', {}, t('im.sysFiles', { count: m.files.count, size: mb(m.files.bytes) }), m.files.missing ? ` · ${t('im.missing', { n: m.files.missing })}` : ''),
    el('div', {}, t('im.roots', { list: asList(m.roots).map((r) => r.name || r.guid).join(', ') })),
  );
  if (!$('im-repoDb').value) $('im-repoDb').value = repo?.name || '';
  if (!$('im-amDb').value) $('im-amDb').value = am?.name || '';
  $('im-paths').replaceChildren(
    el('tr', {}, el('th', {}, t('im.copy')), el('th', {}, t('ex.path')), el('th', {}, t('im.files')), el('th', {}, t('im.targetFolder'))),
    ...asList(m.paths).map((p) => el('tr', {},
      el('td', {}, el('input', { type: 'checkbox', 'data-path': p.pathid, checked: p.files > 0, disabled: !p.files })),
      el('td', {}, p.name), el('td', { class: 'num' }, `${p.files} · ${mb(p.bytes)}`),
      el('td', {}, el('input', { class: 'wide', 'data-target': p.pathid, value: p.fullpath })))));
  target.lock(m.source.engine);
  for (const id of ['im-content', 'im-anon']) $(id).classList.remove('hidden');
}

$('im-test').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const r = await api('/api/db/test', target.get());
    const exists = [$('im-repoDb').value, $('im-amDb').value].filter((n) => n && asList(r.databases).includes(n));
    notify($('im-dbinfo'), `${t('conn.ok')}: ${r.version}${exists.length ? ` · ⚠ ${exists.join(', ')}` : ''}`, exists.length ? 'warn' : 'ok');
  } catch (err) { notify($('im-dbinfo'), err.message, 'error'); }
})()));

function shareMap(root) {
  const m = /^(\\\\[^\\]+\\)([A-Za-z])\$(\\|$)/.exec(root || '');
  return m ? { [`${m[2]}:\\`]: `${m[1]}${m[2]}$\\` } : {};
}

$('im-start').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const paths = asList(pkg.manifest.paths).map((p) => ({
      pathid: p.pathid,
      copyFiles: document.querySelector(`[data-path="${p.pathid}"]`).checked,
      fullpath: document.querySelector(`[data-target="${p.pathid}"]`).value.trim(),
    }));
    const { job } = await api('/api/import', {
      lang, package: pkg.path, target: target.get(), sqlExchange: target.exchange(),
      importRepository: $('im-useRepo').checked, repositoryDb: $('im-repoDb').value.trim(),
      importAccessManager: $('im-useAm').checked, accessManagerDb: $('im-amDb').value.trim(),
      paths, pathMap: shareMap($('im-eloRoot').value.trim()), replaceExisting: $('im-replace').checked, clearCloudCredentials: $('im-clearCloud').checked,
      keepTargetInstallation: $('im-keepInstall').checked,
      prepare: $('im-prepare').checked ? { truncateReport: $('im-truncateReport').checked, indexName: $('im-indexName').value.trim().toLowerCase() } : false, docker: { container: $('im-container').value.trim(), instance: targetDocker },
      anonymize: { password: $('im-setPw').checked ? $('im-password').value : '', clearEmail: $('im-clearEmail').checked, clearLdap: $('im-clearLdap').checked, clearPasswordActions: $('im-clearPwAction').checked },
    });
    follow(job, t('job.import'));
  } catch (err) { showJobError(err.message); }
})()));

// ------------------------------------------------------------------ ELO in Docker

async function loadDocker() {
  try {
    const r = await api('/api/docker/presets', {});
    const select = $('dk-version');
    const keep = select.value;
    select.replaceChildren(...asList(r.presets).map((p) => el('option', { value: p.id }, p.label)));
    if (keep && [...select.options].some((o) => o.value === keep)) select.value = keep;
    $('dk-cache').textContent = `${t('dk.cache')}: ${r.settings?.imageCacheDir || ''}`;
    const list = asList(r.instances);
    $('dk-instances').replaceChildren(list.length ? el('div', { class: 'table-wrap' }, el('table', {},
      el('tr', {}, el('th', {}, t('dk.instance')), el('th', {}, 'ELO'), el('th', {}, t('dk.containers')), el('th', {}, t('dk.links')), el('th', {}, '')),
      ...list.map((i) => {
        const running = asList(i.containers).filter((c) => c.state === 'running').length;
        return el('tr', {},
          el('td', {}, el('strong', {}, i.instance), ` · ${i.repository}`), el('td', {}, i.version),
          el('td', {}, el('span', { class: `badge ${running ? 'on' : 'off'}` }, `${running}/${asList(i.containers).length}`)),
          el('td', {}, el('a', { href: i.links.webClient, target: '_blank', rel: 'noopener' }, 'Web Client'), ' · ', el('a', { href: i.links.adminConsole, target: '_blank', rel: 'noopener' }, 'Admin Console'), ' · ', el('a', { href: i.links.status, target: '_blank', rel: 'noopener' }, 'IX')),
          el('td', { class: 'sys-actions' },
            el('button', { class: 'small primary', onclick: () => useDockerTarget(i.instance) }, icon('link'), t('dk.useTarget')),
            el('button', { class: 'small', onclick: (e) => dockerState(e.currentTarget, i.instance, 'start') }, icon('play'), t('sys.start')),
            el('button', { class: 'small', onclick: (e) => dockerState(e.currentTarget, i.instance, 'stop') }, icon('stop'), t('sys.stop')),
            el('button', { class: 'small ghost', onclick: (e) => removeDocker(e.currentTarget, i.instance) }, icon('trash'), t('dk.remove'))));
      }))) : el('p', { class: 'hint' }, t('dk.noInstances')));
  } catch (err) { notify($('dk-info'), err.message, 'error'); }
}
onTab.docker = () => {
  if (!$('dk-repo').value) $('dk-repo').value = asList(installation?.repositories)[0]?.repository || (pkg?.manifest?.source?.repository ?? 'Repo1');
  loadDocker();
};

function dockerState(button, instance, action) {
  return busy(button, (async () => {
    try { await api('/api/docker/state', { instance, action }); loadDocker(); loadMachines(); }
    catch (err) { notify($('dk-info'), err.message, 'error'); }
  })());
}

function removeDocker(button, instance) {
  if (!window.confirm(t('dk.removeConfirm', { name: instance }))) return;
  busy(button, (async () => {
    try { await api('/api/docker/remove', { instance }); loadDocker(); loadMachines(); }
    catch (err) { notify($('dk-info'), err.message, 'error'); }
  })());
}

async function useDockerTarget(instance) {
  try {
    const r = await api('/api/machines/resolve', { type: 'docker', name: instance });
    chosen.im = `docker:${instance}`;
    fillTarget(r);
    renderSystems('im');
    notify($('im-sys-info'), t('dk.targetSet', { name: instance }), 'ok');
    document.querySelector('[data-tab=import]').click();
  } catch (err) { notify($('dk-info'), err.message, 'error'); }
}

$('dk-refresh').addEventListener('click', loadDocker);
$('dk-install').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const profiles = [$('dk-as').checked ? 'as' : '', $('dk-flows').checked ? 'flows' : ''].filter(Boolean).join(',') || 'none';
    const { job } = await api('/api/docker/install', {
      lang, preset: $('dk-version').value, instance: $('dk-instance').value.trim(), repository: $('dk-repo').value.trim(),
      portOffset: Number($('dk-offset').value) || 0, licenseFile: $('dk-license').value.trim(), credentialsFile: $('dk-cred').value.trim(), profiles,
    });
    follow(job, t('job.install'));
  } catch (err) { showJobError(err.message); }
})()));

// ------------------------------------------------------------------ history

for (const box of document.querySelectorAll('#hi-types input[type=checkbox]')) {
  box.addEventListener('change', () => {
    const all = document.querySelector('#hi-types input[value="*"]');
    if (box === all && all.checked) for (const b of document.querySelectorAll('#hi-types input[type=checkbox]')) b.checked = b === all;
    else if (box !== all && box.checked) all.checked = false;
  });
}

$('hi-load').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const checked = [...document.querySelectorAll('#hi-types input:checked')].map((b) => b.value).filter((v) => v !== '*');
    const extensions = [...checked, ...$('hi-other').value.split(/[,\s]+/).filter(Boolean)];
    const isTarget = $('hi-system').value === 'target';
    const c = isTarget
      ? { db: target.get(), repositoryDb: $('im-repoDb').value.trim() || $('ve-dstRepo').value.trim(), accessManagerDb: $('im-amDb').value.trim() || $('ve-dstAm').value.trim() }
      : { db: source.get(), repositoryDb: $('ex-repoDb').value.trim(), accessManagerDb: $('ex-amDb').value.trim() };
    if (!c.repositoryDb) throw new Error(t('hi.needConn'));
    notify($('hi-info'), t('common.working'));
    const r = await api('/api/history', { ...c, extensions, roots: analysis ? selectedRoots() : [], limit: Number($('hi-limit').value), scope: $('hi-scope').value });
    const items = asList(r.items);
    $('hi-table').replaceChildren(
      el('tr', {}, ...['hi.modified', 'hi.type', 'hi.name', 'hi.folder', 'hi.user', 'hi.version', 'hi.size'].map((k) => el('th', {}, t(k))), el('th', {}, 'Id')),
      ...items.map((i) => el('tr', {}, el('td', { class: 'num' }, i.modified), el('td', {}, el('code', {}, `.${i.ext}`)), el('td', { title: i.comment || '' }, i.name),
        el('td', { class: 'hint' }, i.folder || ''), el('td', {}, i.user), el('td', {}, i.version || ''), el('td', { class: 'num' }, mb(i.bytes)), el('td', { class: 'num' }, i.objid))));
    notify($('hi-info'), t('hi.count', { n: items.length, types: asList(r.extensions).slice(0, 12).map((x) => `.${x.ext} (${x.count})`).join(', ') }), 'ok');
  } catch (err) { notify($('hi-info'), err.message, 'error'); }
})()));

// ------------------------------------------------------------------ verification

onTab.verify = () => {
  const fill = (id, value) => { if (!$(id).value && value) $(id).value = value; };
  fill('ve-srcRepo', $('ex-repoDb').value); fill('ve-srcAm', $('ex-amDb').value);
  fill('ve-dstRepo', $('im-repoDb').value || $('ex-repoDb').value); fill('ve-dstAm', $('im-amDb').value || $('ex-amDb').value);
  fill('ve-eloRoot', $('im-eloRoot').value); fill('ve-ix', $('im-ix').value);
};

$('ve-start').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try {
    const { job } = await api('/api/verify', {
      lang,
      source: { db: source.get(), repositoryDb: $('ve-srcRepo').value.trim(), accessManagerDb: $('ve-srcAm').value.trim() },
      target: { db: target.get(), repositoryDb: $('ve-dstRepo').value.trim(), accessManagerDb: $('ve-dstAm').value.trim() },
      options: { password: $('ve-password').value, checkFiles: $('ve-files').checked, fileSample: Number($('ve-sample').value) || 0,
        ixUrl: $('ve-ix').value.trim(), targetPathMap: shareMap($('ve-eloRoot').value.trim()), roots: analysis ? selectedRoots() : [],
        keepPasswordsOf: $('im-keepInstall').checked ? ['(E10E1000-E100-E100-E100-E10E10E10E42)'] : [] },
    });
    follow(job, t('job.verify'));
  } catch (err) { showJobError(err.message); }
})()));

function renderChecks(r) {
  const label = { ok: t('ve.stOk'), fail: t('ve.stFail'), warn: t('ve.stWarn'), info: t('ve.stInfo'), skip: t('ve.stSkip') };
  const mark = { ok: '✓', fail: '✘', warn: '⚠', info: 'ℹ', skip: '–' };
  return el('div', {},
    el('p', { class: r.ok ? 'ok' : 'error' }, r.ok ? t('ve.ok') : t('ve.diff')),
    el('div', { class: 'table-wrap' }, el('table', {}, el('tr', {}, el('th', {}, t('ve.state')), el('th', {}, t('ve.group')), el('th', {}, t('ve.check')), el('th', {}, t('ve.detail'))),
      ...asList(r.checks).map((c) => el('tr', {}, el('td', {}, el('span', { class: `state ${c.state}` }, `${mark[c.state] || ''} ${label[c.state] || c.state}`)),
        el('td', {}, c.group), el('td', {}, c.name), el('td', { class: 'hint' }, c.detail))))));
}

// ------------------------------------------------------------------ settings

async function loadSettings() {
  try {
    const s = await api('/api/settings', {});
    $('st-cache').value = s.imageCacheDir || '';
    const r = await api('/api/docker/presets', {});
    $('st-versions').replaceChildren(
      el('tr', {}, el('th', {}, t('dk.version')), el('th', {}, 'server'), el('th', {}, 'iSearch'), el('th', {}, t('dk.cache'))),
      ...asList(r.presets).map((p) => el('tr', {}, el('td', {}, p.label.split(' · ')[0]), el('td', {}, el('code', {}, p.server)), el('td', {}, el('code', {}, p.search)),
        el('td', {}, el('span', { class: `badge ${p.cached && p.cached === p.images ? 'on' : p.cached ? 'na' : 'off'}` }, `${p.cached || 0}/${p.images || 8}`)))));
  } catch (err) { notify($('st-info'), err.message, 'error'); }
}
onTab.settings = loadSettings;

$('st-save').addEventListener('click', (e) => busy(e.currentTarget, (async () => {
  try { await api('/api/settings', { imageCacheDir: $('st-cache').value.trim() }); notify($('st-info'), t('st.saved'), 'ok'); loadSettings(); }
  catch (err) { notify($('st-info'), err.message, 'error'); }
})()));

// ------------------------------------------------------------------ job progress

let current = null;

function showJobError(message) {
  $('job').classList.remove('hidden');
  $('job-result').replaceChildren(el('p', { class: 'error' }, message));
  $('job').scrollIntoView({ behavior: 'smooth' });
}

function setProgress(percent, state) {
  const p = Math.max(0, Math.min(100, Number(percent) || 0));
  $('job-bar').style.width = `${p}%`;
  $('job-percent').textContent = `${Math.round(p)} %`;
  $('job-progress').setAttribute('aria-valuenow', String(Math.round(p)));
  $('job-progress').className = `progress ${state}`;
}

// A task that only updates its counter ("Copying files: 120 of 900") replaces the current entry.
function addTask(text) {
  const list = $('job-tasks');
  const last = list.lastElementChild;
  const key = (s) => s.split(':')[0].trim();
  if (last && last.classList.contains('current') && key(last.textContent) === key(text)) { last.textContent = text; $('job-task').textContent = text; return; }
  if (last) { last.classList.remove('current'); last.classList.add('done'); }
  list.append(el('li', { class: 'current' }, text));
  $('job-task').textContent = text;
}

function finishTasks(ok) {
  const last = $('job-tasks').lastElementChild;
  if (last) { last.classList.remove('current'); last.classList.add(ok ? 'done' : 'failed'); }
}

function follow(id, title) {
  current = { id, next: 0 };
  $('job-title').textContent = t('job.running', { title });
  for (const x of ['job-log', 'job-tasks', 'job-result']) $(x).replaceChildren();
  $('job-task').textContent = t('job.preparing');
  $('job-details').open = false;
  setProgress(0, 'running');
  $('job').classList.remove('hidden');
  $('job-cancel').disabled = false;
  $('job').scrollIntoView({ behavior: 'smooth' });
  const tick = async () => {
    if (!current || current.id !== id) return;
    try {
      const s = await api(`/api/jobs/${id}?from=${current.next}`);
      current.next = s.next;
      for (const line of asList(s.lines)) {
        if (line.level === 'progress') { setProgress(line.data?.percent, 'running'); addTask(line.message); continue; }
        $('job-log').append(el('li', { class: line.level }, el('time', {}, line.time), ' ', line.message));
        if (line.level === 'error') $('job-task').textContent = line.message;
      }
      $('job-log').scrollTop = $('job-log').scrollHeight;
      if (!s.done) { setTimeout(tick, 1500); return; }
      $('job-cancel').disabled = true;
      finishTasks(s.ok);
      if (s.ok) { setProgress(100, 'done'); $('job-task').textContent = t('job.done'); }
      else { setProgress(Number($('job-percent').textContent.replace(/\D/g, '')) || 100, 'failed'); $('job-details').open = true; }
      $('job-title').textContent = t(s.ok ? 'job.finished' : 'job.failed', { title });
      $('job-result').replaceChildren(s.ok ? renderResult(s.result) : el('p', { class: 'error' }, s.error || 'Error'));
    } catch (err) { $('job-result').replaceChildren(el('p', { class: 'error' }, err.message)); }
  };
  tick();
}

function renderResult(r) {
  if (r.checks) return renderChecks(r);
  if (r.links) {
    loadDocker(); loadMachines();
    return el('div', {}, el('p', { class: 'ok' }, t('res.eloRunning', { version: r.version, instance: r.instance, repo: r.repository })),
      el('p', {}, el('a', { href: r.links.webClient, target: '_blank', rel: 'noopener' }, 'Web Client'), ' · ', el('a', { href: r.links.adminConsole, target: '_blank', rel: 'noopener' }, 'Admin Console'), ' · ', el('a', { href: r.links.status, target: '_blank', rel: 'noopener' }, 'IX')),
      el('p', { class: 'hint' }, t('res.useTarget')));
  }
  if (r.package) {
    return el('div', {}, el('p', { class: 'ok' }, t('res.package'), ' ', el('code', {}, r.package)), r.zip ? el('p', {}, t('res.zip'), ' ', el('code', {}, r.zip)) : null,
      el('p', { class: 'hint' }, t('res.packageNext')));
  }
  return el('div', {},
    el('p', { class: 'ok' }, t('res.dbs', { list: asList(r.databases).join(', ') })),
    r.verification ? el('p', {}, t('res.check', { ok: r.verification.passwordOk, users: r.verification.users, mails: r.verification.withEmail })) : null,
    asList(r.prepared).length ? el('div', {}, el('h3', {}, t('res.prepared')), el('ul', {}, ...asList(r.prepared).map((s) => el('li', {}, s)))) : null,
    renderReferences(r.references),
    el('h3', {}, t('res.next')), el('ol', {}, ...asList(r.nextSteps).map((s) => el('li', {}, s))));
}

function renderReferences(ref) {
  if (!ref || !asList(ref.hosts).length) return null;
  const db = asList(ref.database), files = asList(ref.files);
  if (!db.length && !files.length) return el('p', { class: 'ok' }, t('res.refsNone', { hosts: asList(ref.hosts).join(', ') }));
  return el('div', {}, el('h3', {}, t('res.refsTitle')),
    el('p', { class: 'warn' }, t('res.refsHint', { hosts: asList(ref.hosts).join(', '), db: db.length, files: files.length })),
    el('ul', {}, ...db.map((d) => el('li', {}, el('code', {}, `${d.table} ${d.key}`), ' = ', d.value)),
      ...files.map((f) => el('li', {}, `${f.entry} `, el('span', { class: 'hint' }, `[${f.objid}] ${asList(f.hosts).join(', ')}`)))));
}

$('job-cancel').addEventListener('click', async () => {
  if (current) await api(`/api/jobs/${current.id}/cancel`, {}).catch(() => {});
});

// ------------------------------------------------------------------ start

api('/api/defaults').then((d) => {
  if (d.eloRoot) $('ex-eloRoot').value = d.eloRoot;
  $('ex-outputDir').value = d.outputDir;
  $('im-dir').value = d.outputDir;
  if (d.postgresBin) { source.set({ postgresBin: d.postgresBin }); target.set({ postgresBin: d.postgresBin }); }
}).catch(() => {});

applyI18n();
const startTab = store.get('eloclone.tab');
if (startTab && document.querySelector(`.tab[data-tab="${startTab}"]`)) document.querySelector(`.tab[data-tab="${startTab}"]`).click();
loadMachines();
