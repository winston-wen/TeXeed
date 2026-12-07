'use strict';

function setupConnectionSettings(storagePrefix, composerLabel, modelsChanged, legacyDefaults) {
  const byId = id => document.getElementById(id);
  const types = { oauth: 'ChatGPT OAuth', magpie: 'Magpie', agy: 'Antigravity CLI (agy)', apiKey: 'API Key' };
  const storageKey = storagePrefix + '-workspaces';
  const catalog = byId('connection-list');
  const overview = byId('connection-overview');
  const typePage = byId('connection-type-page');
  const editor = byId('connection-editor');
  const status = byId('settings-status');
  const dialog = byId('workspace-delete-dialog');
  const name = byId('connection-name');
  const url = byId('connection-url');
  const executable = byId('connection-executable');
  const checkAgy = byId('agy-check');
  const key = byId('connection-key');
  const clearKey = byId('connection-clear-key');
  let editing, removal, authTimer, agyTimer, catalogState, agyEffortOptions = false;
  const drafts = new Map();
  function defaultsFor(type) {
    const model = type === 'magpie' ? 'codex/gpt-6.1-sol' : type === 'agy' ? 'agy-demo-model' : 'gpt-6.1-sol';
    return { model, effort:'服务端默认' };
  }
  function migrateDefaults(saved) {
    if (saved.connections.every(item => typeof item.model === 'string' && typeof item.effort === 'string')) return saved;
    return { ...saved, connections:saved.connections.map(item => ({
      ...(item.id === saved.activeId ? legacyDefaults : defaultsFor(item.type)), ...item
    })) };
  }

  function read() {
    const old = JSON.parse(localStorage.getItem(storageKey) || '{}');
    if (Array.isArray(old.connections)) return migrateDefaults(old);
    const examples = [['personal', '个人账户'], ['team', '示例团队'], ['unknown', '未命名工作区']];
    const connections = examples.filter(([id]) => !old.removed?.includes(id)).map(([id, fallback]) => ({
      id, type:'oauth', name:(old.names?.[id] ?? fallback) || '未命名工作区', identity:'member@example.com'
    }));
    if (old.useKey) connections.push({ id:'legacy-api-key', type:'apiKey', name:'API Key', hasKey:true });
    const selected = old.useKey ? 'legacy-api-key' : old.signedOut ? null : old.active ?? 'personal';
    return migrateDefaults({ ...old, connections, activeId:connections.some(item => item.id === selected) ? selected : null });
  }
  let data;
  try { data = read(); }
  catch { data = { connections:[], activeId:null }; status.textContent = '无法读取已有连接。'; }
  function active() { return data.connections.find(item => item.id === data.activeId); }
  function save(change) {
    try {
      const current = read();
      const updated = change(current);
      if (!updated) { status.textContent = '连接已在其他页面更改，请返回列表重新编辑。'; return false; }
      const normalized = migrateDefaults(updated);
      localStorage.setItem(storageKey, JSON.stringify(normalized));
      data = normalized;
      return true;
    } catch {
      status.textContent = '浏览器无法保存更改，请检查本地存储后重试。';
      return false;
    }
  }
  function show(page, message = '') {
    overview.hidden = page !== overview;
    typePage.hidden = page !== typePage;
    editor.hidden = page !== editor;
    byId('prototype-note').hidden = page === overview;
    status.textContent = message;
    byId('settings').scrollTop = 0;
  }
  function updateActive() {
    const current = active();
    composerLabel.textContent = current?.name || '未激活连接';
    composerLabel.title = current ? current.name + ' · ' + types[current.type] : '未激活连接';
    const identity = JSON.stringify([current?.id, current?.type, current?.model, current?.effort]);
    if (catalogState !== identity) { catalogState = identity; modelsChanged(current); }
    byId('connection-models').hidden = !editing?.id || editing.id !== current?.id;
    catalog.querySelectorAll('[role="switch"]').forEach(button => {
      button.setAttribute('aria-checked', String(button.dataset.id === current?.id));
    });
  }
  function renderList() {
    const rows = document.createDocumentFragment();
    for (const item of data.connections) {
      const row = document.createElement('div');
      row.className = 'connection-entry'; row.setAttribute('role', 'listitem');
      const action = (op, label) => {
        const button = document.createElement('button');
        button.type = 'button'; button.dataset.action = op; button.dataset.id = item.id;
        button.className = 'row-action'; button.textContent = label;
        button.setAttribute('aria-label', label + ' ' + item.name);
        return button;
      };
      const toggle = action('enable', '激活');
      toggle.className = 'connection-toggle'; toggle.textContent = '';
      toggle.setAttribute('role', 'switch'); toggle.disabled = !Object.hasOwn(types, item.type);
      const title = document.createElement('div'); title.className = 'connection-title'; title.textContent = item.name;
      const type = document.createElement('small'); type.textContent = types[item.type] || item.type;
      title.append(type);
      const edit = action('edit', '编辑'); edit.disabled = !Object.hasOwn(types, item.type);
      const remove = action('remove', '删除'); remove.setAttribute('aria-haspopup', 'dialog');
      row.append(toggle, title, edit, remove); rows.append(row);
    }
    catalog.replaceChildren(rows);
    byId('connection-empty').hidden = data.connections.length !== 0;
    updateActive();
  }
  function focusOn(action, id) {
    const control = Array.from(catalog.querySelectorAll('button')).find(b => b.dataset.action === action && b.dataset.id === id);
    (control || byId('connection-new')).focus();
  }
  function stopAuthorization() {
    clearTimeout(authTimer); authTimer = null;
    byId('oauth-login').disabled = false; byId('oauth-cancel').hidden = true;
  }
  function stopAgyCheck() {
    if (agyTimer == null) return;
    clearTimeout(agyTimer); agyTimer = null;
    checkAgy.disabled = false;
  }
  function leave(message = '', rowsChanged = false) {
    stopAuthorization(); stopAgyCheck(); key.value = '';
    const id = editing?.id;
    editing = undefined; drafts.clear();
    show(overview, message);
    if (rowsChanged) renderList(); else updateActive();
    focusOn('edit', id);
  }
  function pickType() {
    if (editing && !editing.id) drafts.set(editing.type, {name:name.value, url:url.value, executablePath:executable.value, identity:editing.identity});
    stopAuthorization(); stopAgyCheck(); key.value = ''; editing = undefined;
    show(typePage); typePage.querySelector('[data-type="oauth"]').focus();
  }
  function openEditor(type, item) {
    stopAuthorization(); stopAgyCheck();
    const draft = !item && drafts.get(type);
    editing = { type, id:item?.id, original:item, identity:item ? item.identity : draft?.identity };
    editor.reset(); key.disabled = false;
    name.value = item?.name ?? draft?.name ?? (type === 'magpie' ? 'Magpie' : '');
    url.value = item?.url || draft?.url || 'http://127.0.0.1:3425/v1';
    executable.value = item?.executablePath ?? draft?.executablePath ?? '';
    byId('connection-edit-title').textContent = (item ? '编辑' : '新建') + ' ' + types[type] + ' 连接';
    byId('connection-edit-back').textContent = item ? '‹ 返回连接列表' : '‹ 选择连接类型';
    byId('oauth-fields').hidden = type !== 'oauth'; byId('magpie-fields').hidden = type !== 'magpie';
    byId('agy-fields').hidden = type !== 'agy';
    byId('key-field').hidden = type !== 'apiKey' && type !== 'magpie'; url.required = type === 'magpie';
    byId('key-label').textContent = type === 'apiKey' ? '替换 API Key' : '网关密钥（可选）';
    byId('clear-key-label').hidden = type !== 'magpie' || !item?.hasKey;
    key.placeholder = item?.hasKey ? '留空保留已保存的密钥' : '仅用于演示';
    byId('oauth-login').textContent = item ? '重新授权' : '通过浏览器登录';
    byId('oauth-identity').textContent = editing.identity || '等待授权';
    byId('oauth-logout').hidden = type !== 'oauth' || !item?.identity;
    byId('connection-models').hidden = !item || item.id !== data.activeId;
    if (!byId('connection-models').hidden) {
      byId('settings-model').value = item.model;
      byId('settings-effort').value = item.effort;
    }
    if (agyEffortOptions !== (type === 'agy')) {
      agyEffortOptions = type === 'agy';
      for (const option of byId('settings-effort').options) {
        option.hidden = option.disabled = agyEffortOptions && option.value !== '服务端默认';
      }
    }
    show(editor); name.focus();
  }
  byId('connection-new').onclick = () => {
    drafts.clear();
    pickType();
  };
  document.querySelectorAll('.connection-back').forEach(button => { button.onclick = () => leave(); });
  byId('connection-edit-back').onclick = () => editing.id ? leave() : pickType();
  typePage.querySelectorAll('[data-type]').forEach(button => {
    button.onclick = () => openEditor(button.dataset.type);
  });
  byId('oauth-logout').onclick = () => {
    stopAuthorization();
    const id = editing.id;
    if (!save(current => {
      const previous = current.connections.find(item => item.id === id);
      if (JSON.stringify(previous) !== JSON.stringify(editing.original)) return null;
      return { ...current, activeId:current.activeId === id ? null : current.activeId,
        connections:current.connections.map(item => item.id === id ? { ...item, identity:'' } : item) };
    })) return;
    openEditor('oauth', data.connections.find(item => item.id === id));
    renderList();
    const pending = '已清除模拟登录，正在模拟撤销远端授权。';
    status.textContent = pending;
    const logoutEditor = editing;
    const failed = ['failure', 'program-failure'].includes(byId('playback-mode').value);
    setTimeout(() => {
      if (editing !== logoutEditor || status.textContent !== pending) return;
      status.textContent = failed ? '已清除模拟登录。模拟远端撤销未确认。' : '已退出模拟登录。';
    }, 400);
  };
  byId('oauth-login').onclick = () => {
    byId('oauth-login').disabled = true; byId('oauth-cancel').hidden = false;
    status.textContent = '正在模拟浏览器授权…';
    authTimer = setTimeout(() => {
      stopAuthorization();
      if (['failure', 'program-failure'].includes(byId('playback-mode').value)) {
        status.textContent = '模拟授权失败，可重新登录。'; return;
      }
      editing.identity = 'member@example.com';
      byId('oauth-identity').textContent = editing.identity;
      status.textContent = '已完成模拟授权，可以保存连接。';
    }, 650);
  };
  byId('oauth-cancel').onclick = () => { stopAuthorization(); status.textContent = '已取消模拟授权。'; };
  function agyExecutablePath() {
    const path = executable.value.trim();
    if (!path || path.startsWith('/')) return path;
    status.textContent = '请输入 agy 可执行文件的绝对路径，或留空自动查找。';
    executable.focus();
  }
  executable.oninput = () => {
    stopAgyCheck();
    status.textContent = '';
  };
  checkAgy.onclick = () => {
    if (agyExecutablePath() === undefined) return;
    checkAgy.disabled = true; status.textContent = '正在模拟检查 Antigravity CLI…';
    const failed = ['failure', 'program-failure'].includes(byId('playback-mode').value);
    agyTimer = setTimeout(() => {
      stopAgyCheck();
      status.textContent = failed ? '模拟检查失败，可核对路径和终端登录后重试。' : '模拟检查通过：Antigravity CLI 连接可用。';
    }, 350);
  };
  clearKey.onchange = () => { if (clearKey.checked) key.value = ''; key.disabled = clearKey.checked; };
  editor.onsubmit = event => {
    event.preventDefault();
    if (!name.value.trim()) { status.textContent = '请填写连接名称。'; name.focus(); return; }
    if (editing.type === 'oauth' && !editing.id && (!editing.identity || authTimer)) {
      status.textContent = '请先完成授权。'; return;
    }
    if (authTimer) stopAuthorization();
    let endpoint, executablePath;
    if (editing.type === 'agy') {
      executablePath = agyExecutablePath();
      if (executablePath === undefined) return;
    }
    if (editing.type === 'magpie') {
      try {
        const entered = new URL(url.value);
        const loopback = ['127.0.0.1', 'localhost', '[::1]'].includes(entered.hostname);
        let path = entered.pathname.replace(/\/+$/, '');
        if (!path) path = '/v1';
        if ((entered.protocol !== 'https:' && !(entered.protocol === 'http:' && loopback)) ||
            entered.username || entered.password || entered.href.includes('?') || entered.href.includes('#') ||
            !path.endsWith('/v1')) throw new Error();
        endpoint = entered.origin + path;
      } catch { status.textContent = '请输入 HTTPS 或本机 HTTP 网关地址，接口路径应以 /v1 结尾。'; url.focus(); return; }
    }
    const change = { id:editing.id || crypto.randomUUID(), type:editing.type, name:name.value.trim() };
    if (!editing.id) Object.assign(change, defaultsFor(editing.type));
    if (!byId('connection-models').hidden) {
      change.model = byId('settings-model').value; change.effort = byId('settings-effort').value;
    }
    if (editing.type === 'oauth') change.identity = editing.identity;
    if (editing.type === 'magpie') change.url = endpoint;
    if (editing.type === 'agy') change.executablePath = executablePath;
    if (editing.type === 'magpie' || editing.type === 'apiKey') change.hasKey = Boolean(key.value || (editing.original?.hasKey && !clearKey.checked));
    const ok = save(current => {
      if (!editing.id) return { ...current, connections:[...current.connections, change] };
      const original = current.connections.find(item => item.id === editing.id);
      if (!original || JSON.stringify(original) !== JSON.stringify(editing.original) ||
          (change.model && current.activeId !== editing.id)) return null;
      return { ...current, connections:current.connections.map(item => item.id === editing.id ? { ...item, ...change } : item) };
    });
    if (ok) {
      const rowsChanged = !editing.id || editing.original.name !== change.name;
      editing.id = change.id;
      leave('已保存连接。', rowsChanged);
    }
  };
  catalog.onclick = event => {
    const button = event.target.closest('button[data-action]');
    if (!button) return;
    const item = data.connections.find(entry => entry.id === button.dataset.id);
    if (!item) return;
    if (button.dataset.action === 'enable') {
      if (data.activeId !== item.id && item.type === 'oauth' && !item.identity) {
        status.textContent = '该连接尚未配置完成或已被删除。'; return;
      }
      if (save(current => current.connections.some(entry => entry.id === item.id) ?
        { ...current, activeId:current.activeId === item.id ? null : item.id } : null)) {
        updateActive();
        status.textContent = active() ? '当前连接为「' + active().name + '」。' : '当前没有激活的连接。';
      }
    } else if (button.dataset.action === 'edit') {
      openEditor(item.type, item);
    } else {
      removal = item;
      byId('workspace-delete-target').textContent = '删除「' + item.name + '」？';
      byId('workspace-delete-detail').textContent = (types[item.type] || item.type) +
        (item.type === 'agy' ? '\n仅移除 TeXeed 的连接配置，不会退出 Antigravity CLI 登录。' : '\n将移除本机保存的连接配置与凭据。');
      button.focus();
      dialog.showModal();
      byId('workspace-delete-cancel').focus();
    }
  };
  byId('workspace-delete-cancel').onclick = () => dialog.close();
  byId('workspace-delete-form').onsubmit = event => {
    event.preventDefault();
    const id = removal?.id;
    const ok = save(current => {
      if (!id || JSON.stringify(current.connections.find(item => item.id === id)) !== JSON.stringify(removal)) return null;
      return { ...current, activeId:current.activeId === id ? null : current.activeId, connections:current.connections.filter(item => item.id !== id) };
    });
    dialog.close();
    if (ok) { renderList(); byId('connection-new').focus(); status.textContent = '已删除连接。'; }
  };
  document.querySelector('[data-setting="refresh"]').onclick = () => {
    status.textContent = active() ? '已刷新演示模型目录。' : '请先激活一个连接。';
  };
  window.addEventListener('storage', event => {
    if (event.key !== storageKey) return;
    try { data = read(); renderList(); } catch { status.textContent = '无法读取连接更改。'; }
  });
  renderList();
  return { active };
}
