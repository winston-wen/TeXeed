(() => {
  'use strict';
  const KEY = 'texeed-branch-reading-prototype-v1';
  const draftKey = id => KEY + '/draft/' + id, viewportKey = id => KEY + '/viewport/' + id, referencesKey = id => KEY + '/references/' + id, formKey = (sessionId, turnId) => KEY + '/form/' + sessionId + '/' + turnId;
  const $ = id => document.getElementById(id);
  const reader = $('reader'), transcript = $('transcript'), composer = $('composer');
  const nativeFieldSizing = CSS.supports('field-sizing', 'content');
  const exerciseVerdictWidths = { '✓': 13.98, '✕': 12.5533, '?': 7.4533 };
  const initialExerciseFeedback = new WeakMap();
  const formResizeObserver = new ResizeObserver(entries => {
    for (const { target } of entries) target.updateFormLines();
  });
  const uid = () => (globalThis.crypto && crypto.randomUUID ? crypto.randomUUID() : Date.now().toString(36) + Math.random().toString(36).slice(2));
  const block = (kind, text) => ({ id: uid(), kind, text });
  const longMath = Array.from({ length: 16 }, (_, i) => `A_{${i + 1}}`).join('+');
  const formulaAssets = { '\\mathbb{Z}_q = \\mathbb{Z}/q\\mathbb{Z}': 'assets/branch-math-1.svg', 'R_q = \\mathbb{Z}_q[x]/(x^n+1)': 'assets/branch-math-2.svg', '7 \\equiv 2 \\pmod{5}': 'assets/branch-math-3.svg', [longMath]: 'assets/branch-math-4.svg' };
  const demoAssetBlocks = () => [block('paragraph', '下面是一张用于演示右键引用的图片：'), { id: uid(), kind: 'image', text: '交互示例图片', alt: '示例图：图表比较', src: 'assets/flight-comparison.svg' }, block('paragraph', '下面是带编号的超宽公式：'), { id: uid(), kind: 'math', text: longMath, number: '(3)', large: true, svg: 'assets/branch-math-4.svg' }, block('paragraph', '接下来是没有编号的超宽公式。'), { id: uid(), kind: 'math', text: longMath, large: true, svg: 'assets/branch-math-4.svg' }, block('paragraph', '这段文字位于无编号公式之后。')];
  const rootBlocks = () => [
    block('heading', '先建立一个整体图景'),
    block('paragraph', '理解 Saber 与 OT 时，先把协议目标和代数计算分开：OT 描述参与者应当获得什么信息；底层代数结构提供可用于构造和分析的运算对象。这里的内容仅为阅读交互示例，不是对 Saber OT 的完整讲解。'),
    block('paragraph', '学习时可以先问三个问题：元素是什么，允许做什么运算，以及哪些信息在计算之后被保留。每个问题都可以单独追问，不必在还没有理解前面的定义时继续读完整篇。'),
    block('heading', '从整数模运算开始'),
    block('paragraph', '先看一个较简单的模型。整数按模数 q 计算时，相差 q 的倍数被视为同一个余数类。加法与乘法都在这些余数类之间进行。例如，模 5 时 4 + 3 与 2 属于同一个余数类。'),
    block('math', '\\mathbb{Z}_q = \\mathbb{Z}/q\\mathbb{Z}'),
    block('paragraph', '这一记号表达的是：把相差 q 的倍数的整数放在同一类中。关于符号、余数类和运算是否良定义，你都可以在此选中文字并发起追问。'),
    block('heading', '从数扩展到多项式'),
    block('paragraph', '接下来可以考虑系数按模 q 运算的多项式。多项式同样可以相加和相乘；如果还规定按照一个多项式取模，就可以把不同的多项式代表视为同一个元素。'),
    block('math', 'R_q = \\mathbb{Z}_q[x]/(x^n+1)'),
    block('paragraph', '这个式子是一个用于说明交互的示例：它把系数的模运算与多项式的模运算写在一起。不要把这里的参数当作对具体协议实现的断言。你可以追问“为什么能这样写”，也可以先问分母符号的意义。'),
    block('paragraph', '在这类结构中，实际计算不仅要看代数式是否有意义，还要看元素如何编码、随机量如何采样，以及计算结果在协议中承担什么角色。这几个问题相关，但不是同一个问题。'),
    block('heading', '区分结构与安全性'),
    block('paragraph', '即使我们理解了运算所在的代数结构，也不能仅凭这个结构断定一个协议安全。还需要检查假设、参与方模型、随机性以及协议证明。一个正确的定义与一个完整的安全结论之间，仍然有许多需要核对的步骤。'),
    block('paragraph', '阅读时遇到不清楚的地方，可以选中句子或公式并选择“从这里追问”；也可以只引用选区，继续留在当前会话。实际决定权在你，图中记录的是你实际创建的会话关系。'),
    block('heading', '回到原文继续阅读'),
    block('paragraph', '完成一个问题的讨论后，你可以返回提问出处。你也可以主动给文中任何选区或段落添加书签，留下自己希望回看的位置。'),
    block('paragraph', '继续阅读之后，如果在另一处遇到疑问，可以再创建一条追问会话。会话关系图会显示它们来自同一篇回答还是另一条追问，并允许你重新打开已经讨论过的问题。'), ...demoAssetBlocks()
  ];
  const initial = () => ({ version: 1, active: 'root', selected: 'root', pending: null, bookmarks: [], sessions: [{ id: 'root', title: 'Saber OT 的代数结构', parent: null, source: null, draft: '', turns: [{ id: 'root-turn', question: '请给我讲讲 Saber OT 底层的代数结构。', answer: rootBlocks(), demo: true }] }] });
  const readState = () => { try { const value = JSON.parse(localStorage.getItem(KEY) || 'null'); const loaded = value && value.version === 1 && Array.isArray(value.sessions) && value.sessions.length ? value : initial(); loaded.pendingBySession ||= {}; loaded.bookmarks ||= []; if (loaded.pending?.parentId && !loaded.pendingBySession[loaded.pending.parentId]) loaded.pendingBySession[loaded.pending.parentId] = loaded.pending; for (const s of loaded.sessions) { s.references ||= []; s.attachments ||= []; for (const turn of s.turns || []) { if (!turn.answer?.some(item => item.kind === 'exercise')) continue; try { const values = JSON.parse(localStorage.getItem(formKey(s.id, turn.id)) || 'null'); if (values && typeof values === 'object' && !Array.isArray(values)) { if (values.values && typeof values.values === 'object') { turn.formValues = values.values; turn.formInvalidations = values.invalidations || {}; } else turn.formValues = values; } } catch { /* Preserve the rest of the session if a form draft is unreadable. */ } } const references = JSON.parse(localStorage.getItem(referencesKey(s.id)) || 'null'); if (Array.isArray(references)) s.references = references; const viewport = localStorage.getItem(viewportKey(s.id)); if (viewport !== null && Number.isFinite(Number(viewport))) s.viewport = Number(viewport); const draft = JSON.parse(localStorage.getItem(draftKey(s.id)) || 'null'); if (draft) { s.draft = draft.draft; if (draft.attachments) s.attachments = draft.attachments; if (draft.pending) loaded.pendingBySession[s.id] = draft.pending; else delete loaded.pendingBySession[s.id]; } const old = loaded.pendingBySession[s.id]; if (old?.kind === 'quote') { if (!s.references.some(r => r.legacyPending)) s.references.push({ id: uid(), blockId: old.blockId, quote: old.quote, textOffset: old.sourceTextOffset, comment: '', selected: true, attachments: [], legacyPending: old }); delete loaded.pendingBySession[s.id]; } } loaded.pending = loaded.pendingBySession[loaded.active] || null; return loaded; } catch { return initial(); } };
  let state = readState(), currentSelection = null, currentParagraph = null, focusedBlock = null, bookmarkCandidate = null, editingReference = null, mapOpen = false, pendingFileReads = 0;
  let formAttachmentOrigin = null, formAttachmentTarget = null, answerMarking = false, answerMarkingStatusTimer = null;
  function setAnswerMarking(active) {
    const was = answerMarking; answerMarking = active; transcript.classList.toggle('answer-marking', active);
    if (answerMarkingStatusTimer !== null) { clearTimeout(answerMarkingStatusTimer); answerMarkingStatusTimer = null; }
    if (active) $('status').textContent = '回答批注模式：选择文字或内容区域；Esc 退出。';
    else if (was && (!$('status').textContent || $('status').textContent === '回答批注模式：选择文字或内容区域；Esc 退出。')) {
      const message = '已退出回答批注模式。'; $('status').textContent = message;
      answerMarkingStatusTimer = setTimeout(() => { answerMarkingStatusTimer = null; if ($('status').textContent === message) $('status').textContent = ''; }, 3000);
    }
  }
  state.pausedFollowups ||= {};
  for (const [id, items] of Object.entries(state.followups || {})) if (items.length) {
    state.pausedFollowups[id] = true;
    for (const item of items.filter(entry => entry.kind === 'steer')) {
      if (item.state === 'dispatching') item.state = 'unknown';
      else if (item.state === 'pending') item.state = 'failed';
    }
  }
  const mockSteers = new Map();
  const running = new Set();
  const session = id => state.sessions.find(s => s.id === id);
  const current = () => session(state.active) || state.sessions[0];
  function defaultModel() { return state.defaultModel || 'gpt-6.1-sol'; }
  function defaultEffort() { return state.defaultEffort || '高'; }
  function sessionModel(s = current()) { return s.model || defaultModel(); }
  function sessionEffort(s = current()) { return s.effort ?? (sessionModel(s) === defaultModel() ? defaultEffort() : prototypeComposerModels.serverDefault); }
  const fixtureModels = [['gpt-6.1-sol', 'GPT-6.1-Sol'], ['example-model-b', '示例模型 B']];
  function renderModelChoices() {
    const model = sessionModel();
    prototypeComposerModels.setOptions($('conversation-model'), fixtureModels, model);
    prototypeComposerModels.setOptions($('conversation-effort'), prototypeComposerModels.effortOptions(model), sessionEffort());
    prototypeComposerModels.renderUsage($('context-usage'), model, current().contextUsage);
  }
  function isBlankSession(s) { return s.title === '新对话' && !s.parent && !s.source && !(s.turns || []).length && !s.draft && !(s.references || []).length && !(s.attachments || []).length && (!s.model || s.model === defaultModel()) && (!s.effort || s.effort === defaultEffort()) && !state.pendingBySession?.[s.id] && !(state.followups?.[s.id] || []).length && !(state.bookmarks || []).some(b => b.sessionId === s.id) && !state.sessions.some(child => child.parent === s.id) && Object.keys(s).every(k => ['id','title','parent','source','draft','turns','references','attachments','viewport','model','effort'].includes(k)); }
  function trimBlankSessions() {
    const blanks = state.sessions.filter(isBlankSession); if (blanks.length < 2) return;
    const keep = blanks.find(s => s.id === state.active) || blanks[0];
    state.sessions = state.sessions.filter(s => !isBlankSession(s) || s === keep);
    if (!session(state.selected)) state.selected = state.active;
  }
  trimBlankSessions();
  function ensureSession(s) { s.references ||= []; s.attachments ||= []; return s; }
  function pendingReferences(s) { return ensureSession(s).references.filter(ref => !(ref.sourceLocked && s.parent && s.source && s.turns?.length)); }
  function save() { try { state.pendingBySession ||= {}; if (state.pending?.parentId === state.active) state.pendingBySession[state.active] = state.pending; else delete state.pendingBySession[state.active]; localStorage.setItem(KEY, JSON.stringify(state)); localStorage.removeItem(draftKey(state.active)); localStorage.removeItem(referencesKey(state.active)); return true; } catch { $('status').textContent = '当前浏览器无法保存示例会话。'; return false; } }
  function saveDraft() { try { localStorage.setItem(draftKey(state.active), JSON.stringify({ draft: current().draft, attachments: ensureSession(current()).attachments, pending: state.pending?.parentId === state.active ? state.pending : null })); return true; } catch { $('status').textContent = '当前浏览器无法保存示例草稿。'; return false; } }
  function saveReferences() { try { localStorage.setItem(referencesKey(state.active), JSON.stringify(ensureSession(current()).references)); return true; } catch { $('status').textContent = '当前浏览器无法保存引用。'; return false; } }
  function saveForm(turn) { try { localStorage.setItem(formKey(state.active, turn.id), JSON.stringify({ values: turn.formValues, invalidations: turn.formInvalidations || {} })); return true; } catch { $('status').textContent = '无法保存填写内容，请检查浏览器存储。'; return false; } }
  let readerPositionVersion = 0;
  function cancelReaderPosition() { ++readerPositionVersion; }
  function queueReaderPosition(apply) {
    const version = ++readerPositionVersion;
    const sessionId = state.active;
    requestAnimationFrame(() => {
      if (version === readerPositionVersion && state.active === sessionId) apply();
    });
  }
  function jumpToAnchor(pos) {
    queueReaderPosition(() => {
      const el = pos && pos.blockId ? transcript.querySelector(`[data-block-id="${CSS.escape(pos.blockId)}"]`) : null;
      if (pos?.successMessage) $('status').textContent = el ? pos.successMessage : '无法定位提问出处。';
      let anchorRect = null;
      if (el && Number.isInteger(pos.textOffset)) {
        const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, { acceptNode: node => node.parentElement?.closest('.associated') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT }); let node, left = pos.textOffset, target = null;
        while ((node = walker.nextNode())) { if (left <= node.length) { target = node; break; } left -= node.length; }
        if (target) { const range = document.createRange(); range.setStart(target, Math.min(left, target.length)); range.collapse(true); anchorRect = range.getBoundingClientRect(); }
      }
      if (el && pos.center) {
        const rect = anchorRect || el.getBoundingClientRect();
        const anchorY = rect.top;
        reader.scrollTop += anchorY - reader.getBoundingClientRect().top - reader.clientHeight / 2;
      }
      else if (el && anchorRect) reader.scrollTop += anchorRect.top - reader.getBoundingClientRect().top - (pos.lineY || 0);
      else if (el) reader.scrollTop += el.getBoundingClientRect().top - reader.getBoundingClientRect().top + (pos.offset || 0);
      if (el) { el.classList.add('source-flash'); setTimeout(() => el.classList.remove('source-flash'), 3000); }
    });
  }
  function persistCurrent() {
    if (state.pending && state.pending.kind === 'branch' && state.pending.parentId === state.active) state.pending.draft = composer.value;
    else current().draft = composer.value;
    save();
  }
  function appendText(tag, cls, text, parent) { const el = document.createElement(tag); if (cls) el.className = cls; el.textContent = text; parent.appendChild(el); return el; }
  function quoteElement(parent, label, text) { const quote = document.createElement('div'); quote.className = 'quoted'; const prefix = document.createElement('span'); prefix.textContent = label + '：'; quote.append(prefix, document.createTextNode(text)); parent.appendChild(quote); }
  function renderReferencePreview(parent, ref, compact = false) {
    const box = document.createElement('div'); box.className = 'reference-preview';
    if (compact && (!ref.kind || ref.kind === 'text')) {
      box.innerHTML = renderReferenceSummary(ref.quote || '所选内容'); parent.appendChild(box); return box;
    }
    if (compact && ref.kind === 'math' && ref.large && ref.math) {
      box.innerHTML = renderReferenceSummary('\\(' + ref.math + '\\)'); parent.appendChild(box); return box;
    }
    if (compact && ref.kind === 'math' && ref.large && ref.svg) {
      const clip = document.createElement('span'); clip.className = 'quote-math-window';
      const img = document.createElement('img'); img.src = ref.svg; img.className = 'formula-svg'; img.alt = ref.quote || '公式';
      img.addEventListener('load', refreshReferenceClips);
      img.addEventListener('error', () => { clip.textContent = ref.quote || '公式'; refreshReferenceClips(); });
      const more = document.createElement('span'); more.className = 'quote-math-more'; more.textContent = '…'; more.hidden = true; more.setAttribute('aria-hidden', 'true');
      clip.appendChild(img); box.append(clip, more); parent.appendChild(box); return box;
    }
    if (ref.kind === 'math' && ref.svg && !ref.large) {
      const img = document.createElement('img'); img.src = ref.svg; img.className = 'formula-svg'; img.alt = ref.quote || '公式';
      const fallback = document.createElement('div'); fallback.className = 'reference-caption'; fallback.textContent = ref.quote || '公式'; fallback.hidden = true;
      const useFallback = () => { img.hidden = true; fallback.hidden = false; };
      img.addEventListener('load', () => { if (img.naturalWidth > 420 || img.naturalHeight > 55) useFallback(); });
      img.addEventListener('error', useFallback); box.append(img, fallback); parent.appendChild(box); return box;
    }
    appendText('div', ref.kind === 'math' ? 'reference-caption' : '', ref.quote || '所选内容', box); parent.appendChild(box); return box;
  }
  function attachmentGroups(attachments) {
    const groups = [], directories = new Map();
    for (const file of attachments || []) {
      const path = (file.path || file.name || '').replaceAll('\\', '/');
      if (file.referenceKind === 'file') { groups.push({ files: [file], label: path, directory: false }); continue; }
      const directory = file.directory || (path.includes('/') ? path.split('/')[0] + '/' : '');
      if (!directory) { groups.push({ files: [file], label: path, directory: false }); continue; }
      const key = file.attachmentGroup || 'legacy:' + directory;
      let group = directories.get(key);
      if (!group) { group = { files: [], label: directory.replace(/[\\/]+$/, '') + '/', directory: true }; directories.set(key, group); groups.push(group); }
      group.files.push(file);
    }
    return groups;
  }
  function appendAttachmentThumbnail(parent, file) {
    const img = document.createElement('img');
    img.alt = file.name;
    img.addEventListener('error', () => img.remove(), {once:true});
    img.src = file.data;
    parent.appendChild(img);
  }
  function renderAttachments(parent, attachments, scope, ownerId) { for (const group of attachmentGroups(attachments)) { const file = group.files[0], chip = document.createElement('span'); chip.className = 'attachment-chip'; const image = !group.directory && file.type?.startsWith('image/') && file.data; const icon = scope === 'main' ? document.createElement('div') : chip; if (icon !== chip) { icon.className = 'attachment-icon'; chip.appendChild(icon); } if (image && (scope !== 'main' || $('attachments-panel').open)) appendAttachmentThumbnail(icon, file); if (group.directory) { const label = document.createElement('span'); label.className = 'folder-path'; label.title = group.label; const path = group.label.slice(0, -1); const separator = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\')); const leaf = path.slice(separator + 1); const points = Array.from(leaf); const tail = separator >= 0 && points.length <= 12 ? path.slice(separator) : points.slice(-12).join(''); appendText('span', 'folder-path-stem', path.slice(0, path.length - tail.length), label); appendText('span', 'folder-path-tail', tail, label); appendText('span', 'folder-path-slash', '/', label); chip.appendChild(label); } else appendText('span', '', group.label, chip); if (file.formOrigin) appendText('span', 'attachment-purpose', '来自回答控件 · ' + file.formOrigin.purpose, chip); if (scope) { const remove = document.createElement('button'); remove.type = 'button'; remove.textContent = '×'; remove.dataset.attachmentRemove = file.id; remove.dataset.attachmentScope = scope; if (ownerId) remove.dataset.referenceId = ownerId; remove.setAttribute('aria-label', '移除附件 ' + group.label); chip.appendChild(remove); } parent.appendChild(chip); } }
  function textWithoutLinks(node, readingClipboard = false) {
    if (node.nodeType === Node.TEXT_NODE) return node.nodeValue || '';
    if (node.nodeType !== Node.ELEMENT_NODE && node.nodeType !== Node.DOCUMENT_FRAGMENT_NODE) return '';
    if (node.nodeType === Node.ELEMENT_NODE && node.matches('.associated, .unresolved-associated')) return '';
    if (readingClipboard && node.nodeType === Node.ELEMENT_NODE && node.matches('input,textarea,select,.exercise-verdict')) {
      return node.dataset.clipboardSource || '';
    }
    const children = Array.from(node.childNodes), parts = [];
    for (const child of children) {
      const text = textWithoutLinks(child, readingClipboard); if (!text) continue;
      if (parts.length && child.nodeType === Node.ELEMENT_NODE && child.matches('.passage')) parts.push('\n');
      parts.push(text);
    }
    return parts.join('');
  }
  function occurrenceOffsets(text, fragment) {
    const matches = []; if (!fragment) return matches;
    for (let at = 0; (at = text.indexOf(fragment, at)) !== -1; at++) matches.push(at);
    return matches;
  }
  function legacyLinkOffset(item, source, markerLength) {
    const text = item.text || '', quote = source.quote;
    if (!quote || quote.length >= 2000) return null;
    if (source.blockId === item.id) {
      const start = Number.isInteger(source.textOffset) ? Math.max(0, source.textOffset - markerLength) : null;
      if (start !== null) { const suffix = text.slice(start), leading = suffix.length - suffix.trimStart().length; if (suffix.slice(leading).startsWith(quote)) return start + leading + quote.length; }
      const matches = occurrenceOffsets(text, quote); return matches.length === 1 ? matches[0] + quote.length : null;
    }
    const pieces = quote.split(/\r?\n+/).map(part => part.trim()).filter(Boolean);
    if (pieces.length < 2) return null;
    const turn = current().turns.find(t => t.answer.some(block => block.id === source.blockId) && t.answer.some(block => block.id === item.id));
    if (!turn) return null;
    const firstIndex = turn.answer.findIndex(block => block.id === source.blockId), lastIndex = turn.answer.findIndex(block => block.id === item.id);
    if (lastIndex <= firstIndex) return null;
    const between = turn.answer.slice(firstIndex + 1, lastIndex), first = turn.answer[firstIndex];
    if (first.kind !== 'paragraph' || between.some(block => block.kind !== 'paragraph') || pieces.length !== between.length + 2) return null;
    if (between.some((block, i) => (block.text || '').trim() !== pieces[i + 1])) return null;
    const firstText = first.text || '', start = Number.isInteger(source.textOffset) ? Math.max(0, source.textOffset) : null;
    if (start !== null) { if (firstText.slice(start).trim() !== pieces[0]) return null; }
    else if (occurrenceOffsets(firstText, pieces[0]).filter(at => firstText.slice(at).trim() === pieces[0]).length !== 1) return null;
    const last = pieces.at(-1), leading = text.length - text.trimStart().length;
    return text.slice(leading).startsWith(last) ? leading + last.length : null;
  }
  function branchLink(child) { const link = document.createElement('button'); link.type = 'button'; link.className = 'associated'; const icon = document.createElement('span'); icon.className = 'reading-bubble'; icon.textContent = window.readingChatBubble || '🗨️'; link.append(icon, document.createTextNode(' ' + child.title)); link.title = child.title; link.dataset.openSession = child.id; return link; }
  let sameSessionLinks = new Map();
  function indexSameSessionLinks() {
    const owners = new Map(), sourceTurns = new Map(), here = current();
    for (const session of state.sessions) for (const [i, turn] of (session.turns || []).entries()) for (const item of turn.answer || []) {
      if (!item.id) continue;
      const existing = owners.get(item.id); owners.set(item.id, existing && existing !== session.id ? null : existing === null ? null : session.id);
      if (session.id === here.id) sourceTurns.set(item.id, i);
    }
    const links = new Map();
    for (const [index, turn] of here.turns.entries()) for (const source of turn.references || []) {
      if (source.sourceLocked || !source.blockId || (source.sessionId ? source.sessionId !== here.id : owners.get(source.blockId) !== here.id)) continue;
      const origin = sourceTurns.get(source.blockId), end = source.endBlockId || source.blockId;
      if (origin === undefined || origin >= index || sourceTurns.get(end) !== origin) continue;
      if (!links.has(end)) links.set(end, []);
      links.get(end).push({ source, turnId: turn.id, number: index + 1 });
    }
    sameSessionLinks = links;
  }
  function turnLink(target) {
    const link = document.createElement('button'); link.type = 'button'; link.className = 'associated';
    const icon = document.createElement('span'); icon.className = 'reading-bubble'; icon.textContent = window.readingChatBubble || '🗨️';
    link.append(icon, document.createTextNode(' [' + target.number + ']')); link.title = '跳转到第 ' + target.number + ' 轮'; link.dataset.openTurn = target.turnId; return link;
  }
  function refreshLocalSources(references) {
    indexSameSessionLinks();
    const ids = new Set(references.filter(ref => !ref.sessionId || ref.sessionId === current().id).map(ref => ref.endBlockId || ref.blockId).filter(Boolean));
    for (const id of ids) {
      const old = transcript.querySelector('[data-block-id="' + CSS.escape(id) + '"]'); if (!old) continue;
      const turnIndex = current().turns.findIndex(turn => turn.answer.some(item => item.id === id)); if (turnIndex < 0) continue;
      const turn = current().turns[turnIndex], itemIndex = turn.answer.findIndex(item => item.id === id), item = turn.answer[itemIndex];
      const heading = turn.answer.slice(0, itemIndex + 1).filter(block => block.kind === 'heading').length;
      const temp = document.createElement('div'); renderBlock(temp, item, turnIndex + 1, heading);
      const replacement = temp.firstElementChild; if (!replacement) continue;
      replacement.hidden = old.hidden;
      if (old.hasAttribute('aria-expanded')) replacement.setAttribute('aria-expanded', old.getAttribute('aria-expanded'));
      if (temp.children[1]?.dataset.linkFor === id) temp.children[1].hidden = old.hidden;
      const oldExtra = old.nextElementSibling?.dataset.linkFor === id ? old.nextElementSibling : null;
      old.replaceWith(...temp.childNodes); oldExtra?.remove(); window.alignReadingMedia?.(replacement);
    }
  }
  function formState(turn) {
    const turns = current().turns, index = turns.indexOf(turn); let submitted = -1, graded = -1, assessment = null;
    for (let i = index + 1; i < turns.length; i++) { if ((turns[i].formResponses || []).some(item => item.turnId === turn.id)) submitted = i; if (turns[i].formAssessment?.turnId === turn.id) { graded = i; assessment = turns[i].formAssessment; } }
    const submissionId = submitted >= 0 ? turns[submitted].id : null;
    return { locked: submitted >= 0 && graded < submitted && turn.formUnlockedSubmissionId !== submissionId, assessment, submissionId, submission: turns[submitted] };
  }
  function updateExerciseAttachment(button, turn, form = formState(turn)) {
    const purpose = button.dataset.formPurpose;
    const belongs = file => file.formOrigin?.turnId === turn.id && file.formOrigin.fieldId === button.dataset.formField;
    const pending = form.locked ? [] : ensureSession(current()).attachments.filter(belongs);
    const previous = (form.submission?.attachments || []).filter(belongs).map(file => file.path || file.name);
    const count = form.locked ? previous.length : pending.filter(file => file.selected !== false).length;
    const title = purpose + ' · 添加附件' + (count ? ` · ${form.locked ? '已提交' : '已选择'} ${count} 项` : '') +
      (!form.locked && previous.length ? ` · 上次提交 ${previous.length} 项` : '');
    if (button.textContent !== title) button.textContent = title;
    const lines = form.locked ? (previous.length ? ['本次提交：', ...previous] : ['未提交附件']) : [
      ...(previous.length ? ['上次提交（不会自动再次上传）：', ...previous] : []),
      ...pending.map(file => (file.selected === false ? '未勾选：' : '待发送：') + (file.path || file.name))
    ];
    const help = [purpose, ...lines].join('\n');
    if (button.title !== help) button.title = help;
  }
  function refreshExerciseAttachments() {
    for (const button of transcript.querySelectorAll('[data-form-field]')) {
      const turn = current().turns.find(item => item.id === button.dataset.formTurn);
      if (turn) updateExerciseAttachment(button, turn);
    }
  }
  const gradePausedMessage = '表单已重新开放；排队已暂停，请检查答案后选择是否继续。';
  function pausePendingFollowups(id) {
    const previous = state.pausedFollowups;
    const hasPending = (state.followups?.[id] || [])
      .some(item => item.kind !== 'steer' && (!item.state || item.state === 'pending'));
    if (previous?.[id] || !hasPending) return false;
    state.pausedFollowups = { ...previous, [id]: true };
    return true;
  }
  function unlockForm(turn) {
    const form = formState(turn); if (!form.locked) return false;
    const id = current().id, previousPauses = state.pausedFollowups;
    const previous = turn.formUnlockedSubmissionId; turn.formUnlockedSubmissionId = form.submissionId;
    const pause = pausePendingFollowups(id);
    if (!save()) {
      turn.formUnlockedSubmissionId = previous;
      if (pause) state.pausedFollowups = previousPauses;
      return false;
    }
    if (pause) {
      renderFollowups();
      $('status').textContent = '题目已解锁，排队已暂停；填写后可继续。';
    }
    return true;
  }
  let dismissFormUnlock = null, pendingFormUnlock = null, formUnlockTarget = null, reactivateFormUnlock = null, restoringUnlockFocus = false;
  let dismissPracticeFileMenu = null;
  const formUnlockLabel = '解锁本轮题目';
  function focusWithoutUnlockPrompt(target) {
    restoringUnlockFocus = true;
    try { target.focus({ preventScroll: true }); } finally { restoringUnlockFocus = false; }
  }
  function offerFormUnlock(turn, target, focusCommand = false) {
    if (restoringUnlockFocus) return;
    if (formUnlockTarget === target || pendingFormUnlock?.turn === turn) {
      if (formUnlockTarget !== target) pendingFormUnlock.move(target);
      reactivateFormUnlock?.(focusCommand);
      return;
    }
    dismissFormUnlock?.();
    const popover = document.createElement('div'); popover.className = 'exercise-unlock-popover';
    const message = document.createElement('span'); message.textContent = '已锁定';
    const button = document.createElement('button'); button.type = 'button'; button.textContent = formUnlockLabel;
    button.title = '保留已提交的答案，重新填写本轮题目'; popover.append(message, button);
    let waiting = null;
    document.body.appendChild(popover);
    const position = () => {
      if (!target.isConnected) { dismiss(); return; }
      popover.classList.toggle('exercise-unlock-multiline', target.closest('.exercise-multiline') !== null);
      const rect = target.getBoundingClientRect(), size = popover.getBoundingClientRect();
      popover.style.left = Math.max(0, Math.min(rect.left, innerWidth - size.width)) + 'px';
      popover.style.top = Math.max(0, Math.min(innerHeight - size.height, rect.bottom + size.height <= innerHeight ? rect.bottom : rect.top - size.height)) + 'px';
    };
    const dismiss = () => {
      waiting?.abort(); waiting = null; popover.remove();
      document.removeEventListener('keydown', keys, true);
      window.removeEventListener('resize', position);
      if (dismissFormUnlock === dismiss) {
        dismissFormUnlock = null; pendingFormUnlock = null; formUnlockTarget = null; reactivateFormUnlock = null;
      }
    };
    const keys = event => {
      if (event.key === 'Escape' && document.activeElement === button) {
        dismiss();
        focusWithoutUnlockPrompt(target.matches('input[type=radio],input[type=checkbox]') ? $('conversation-view') : target);
        event.preventDefault(); event.stopImmediatePropagation();
      }
      else if (event.key === 'Tab' && !event.shiftKey && document.activeElement === target && !button.disabled && !running.has(current().id)) {
        if (!waiting) position();
        button.focus({ preventScroll: true }); event.preventDefault();
      } else if (event.key === 'Tab' && event.shiftKey && document.activeElement === button) {
        focusWithoutUnlockPrompt(target); event.preventDefault();
      }
    };
    formUnlockTarget = target; dismissFormUnlock = dismiss;
    reactivateFormUnlock = focus => {
      if (!waiting) { button.disabled = running.has(current().id); position(); }
      if (focus && !button.disabled) button.focus({ preventScroll: true });
    };
    document.addEventListener('keydown', keys, true); window.addEventListener('resize', position);
    reactivateFormUnlock(focusCommand);
    const restorePrompt = text => {
      waiting?.abort(); waiting = null; pendingFormUnlock = null;
      message.textContent = text || '已锁定'; button.textContent = formUnlockLabel; position();
    };
    const completeUnlock = () => {
      if (!unlockForm(turn)) { restorePrompt(''); return; }
      const root = target.closest('.turn') || target.closest('.exercise');
      root.querySelectorAll('.exercise').forEach(exercise => {
        exercise.querySelectorAll('[aria-disabled="true"],[readonly]').forEach(control => {
          control.removeAttribute('aria-disabled'); if ('readOnly' in control) control.readOnly = false;
        });
        for (const filePicker of exercise.querySelectorAll('[data-form-field]')) updateExerciseAttachment(filePicker, turn);
        const status = exercise.querySelector('.exercise-locked'); if (status) status.textContent = '已解锁，可修改后再次提交。';
      });
      dismiss(); $('conversation-view').focus({ preventScroll: true });
    };
    button.addEventListener('click', () => {
      if (waiting) { dismiss(); return; }
      if (running.has(current().id)) return;
      const images = [...(target.closest('.turn') || target.closest('.exercise')).querySelectorAll('img')].filter(img => !img.complete);
      const fontPending = document.fonts?.status === 'loading';
      if (!fontPending && !images.length) { completeUnlock(); return; }
      waiting = new AbortController(); const signal = waiting.signal;
      pendingFormUnlock = { turn, move: anchor => { target = anchor; formUnlockTarget = anchor; position(); } };
      message.textContent = '正在排版，稍后解锁'; button.textContent = '取消'; position();
      const tasks = images.map(img => new Promise(resolve => {
        img.addEventListener('load', () => resolve(true), { once: true, signal });
        img.addEventListener('error', () => resolve(false), { once: true, signal });
        signal.addEventListener('abort', () => resolve(false), { once: true });
        if (img.complete) resolve(img.naturalWidth > 0);
      }));
      if (fontPending) tasks.push(document.fonts.ready.then(() => true, () => false));
      Promise.all(tasks).then(results => {
        if (signal.aborted) return;
        if (!target.isConnected || !current().turns.includes(turn) || !formState(turn).locked) { dismiss(); return; }
        if (results.every(Boolean)) completeUnlock();
        else restorePrompt('公式排版失败，题目仍锁定');
      });
    });
  }
  function gradeDemo(question, responses) {
    if (!/批改|判题|判对错|对错|评分|检查.*答案/.test(question) && !(question.length === 0 && responses.length)) return null;
    const latest = responses.at(-1) || current().turns.flatMap(turn => turn.formResponses || []).at(-1); if (!latest) return null;
    const expected = { Aa: '83', Ab: '10', Ac: '10', Ba: '84', Bb: '11', Bc: '11' }, fields = {};
    for (const [id, answer] of Object.entries(expected)) { const value = latest.values[id] || ''; if (value.trim()) fields[id] = { value, correct: value.trim() === answer }; }
    return Object.keys(fields).length ? { id: uid(), turnId: latest.turnId, fields } : null;
  }
  let practiceFocusRequest = 0;
  function revealPracticeFocus(target, fromTabIn) {
    const request = ++practiceFocusRequest;
    const table = target.closest('.exercise-table');
    if (table) {
      const reveal = () => {
        const viewport = table.getBoundingClientRect(), current = target.getBoundingClientRect();
        if (current.left < viewport.left) table.scrollLeft += current.left - viewport.left;
        else if (current.right > viewport.right) table.scrollLeft += current.right - viewport.right;
      };
      if (table === fromTabIn && table.scrollWidth > table.clientWidth) {
        table.scrollLeft = 0;
        requestAnimationFrame(() => requestAnimationFrame(() => {
          if (request === practiceFocusRequest && document.activeElement === target && table.scrollLeft === 0) reveal();
        }));
      } else {
        const rect = target.getBoundingClientRect();
        if (rect.left < table.getBoundingClientRect().left &&
            target.matches('button,input[type=radio],input[type=checkbox]')) table.scrollLeft = 0;
        reveal();
      }
    }
    const viewport = reader.getBoundingClientRect(), rect = target.getBoundingClientRect();
    if (rect.top < viewport.top) reader.scrollTop += rect.top - viewport.top;
    else if (rect.bottom > viewport.bottom) reader.scrollTop += rect.bottom - viewport.bottom;
  }
  function practiceNavigation(event, exercise, turn) {
    if (event.defaultPrevented || event.ctrlKey || event.altKey || event.metaKey) return;
    const source = event.target;
    const tab = event.key === 'Tab';
    const directional = ['ArrowLeft', 'ArrowRight'].includes(event.key) &&
      source.matches('.exercise-choice input,.exercise-file-button[aria-expanded=false]:not([aria-disabled=true])');
    if (!tab && !directional) return;
    if (tab && !event.shiftKey && source.readOnly && formState(turn).locked) {
      event.preventDefault(); offerFormUnlock(turn, source, true); return;
    }
    const container = exercise.closest('.turn') || exercise;
    const controls = [...container.querySelectorAll('.exercise input,.exercise textarea,.exercise .exercise-file-button')]
      .filter(item => !item.disabled && item.getAttribute('aria-disabled') !== 'true' && item.getClientRects().length)
      .map(item => ({ item, rect: item.getBoundingClientRect() }));
    const origin = controls.find(entry => entry.item === source);
    if (!origin) return;
    let next;
    if (tab) {
      controls.sort((a, b) => a.rect.top - b.rect.top || a.rect.left - b.rect.left);
      next = controls[controls.indexOf(origin) + (event.shiftKey ? -1 : 1)]?.item;
      if (!next) {
        next = event.shiftKey ? reader : container.querySelector('.reply-time');
        if (next && next !== reader) next.tabIndex = -1;
      }
    } else {
      const direction = event.key === 'ArrowLeft' ? -1 : 1;
      const x = rect => (rect.left + rect.right) / 2;
      const distance = rect => (x(rect) - x(origin.rect)) * direction;
      next = controls.filter(({ rect }) => distance(rect) > 0 && rect.top < origin.rect.bottom && rect.bottom > origin.rect.top)
        .sort((a, b) => distance(a.rect) - distance(b.rect))[0]?.item;
      if (source.closest('.exercise-choice')) event.preventDefault();
    }
    if (!next) return;
    event.preventDefault();
    next.focus({ preventScroll: true });
    if (next !== reader) revealPracticeFocus(next, tab ? source.closest('.exercise-table') : null);
  }
  function turnNavigation(event) {
    if (event.defaultPrevented || event.key !== 'Tab' || event.altKey || event.ctrlKey || event.metaKey) return;
    const source = event.target;
    const turn = source.closest('.turn');
    if (!turn) return;
    const question = row => row?.querySelector('.turn-question');
    const sent = turn.querySelector('.sent-time');
    const body = turn.querySelector('[data-block-id]:not([hidden])');
    const reply = row => row?.querySelector('.reply-time');
    let next;
    if (source === question(turn)) next = event.shiftKey ? reply(turn.previousElementSibling) : sent;
    else if (source === sent) next = event.shiftKey ? question(turn) : body || reply(turn);
    else if (source === body) next = event.shiftKey ? sent : reply(turn);
    else if (source === reply(turn)) next = event.shiftKey ? body || sent : question(turn.nextElementSibling) || composer;
    if (!next) return;
    event.preventDefault();
    if (!next.hasAttribute('tabindex') && next !== composer) next.tabIndex = -1;
    next.focus({ preventScroll: true });
    if (next !== composer) next.scrollIntoView({ block: 'nearest' });
  }
  function mountMultilineAnswer(note, numbers, mirror) {
    const numberTrack = document.createElement('span');
    numbers.append(numberTrack);
    let gutterOffset = 0;
    const syncScroll = () => {
      if (note.scrollTop === gutterOffset) return;
      gutterOffset = note.scrollTop;
      numberTrack.style.transform = `translateY(${-gutterOffset}px)`;
    };
    let lastWidth = 0, lastText = null, lastDigits = 0;
    const updateLines = () => {
      if (!note.isConnected) { formResizeObserver.unobserve(note); return; }
      const width = note.clientWidth, text = note.value;
      if (!width || width === lastWidth && text === lastText) return;
      const lines = text.split('\n');
      const digits = String(lines.length).length;
      if (digits !== lastDigits) {
        numbers.style.setProperty('--gutter-digits', digits);
        lastDigits = digits;
      }
      const style = getComputedStyle(note);
      if (!nativeFieldSizing) {
        const scrollTop = note.scrollTop;
        const frameHeight = note.offsetHeight - note.clientHeight;
        note.style.minHeight = '0';
        note.style.height = '0px';
        note.style.height = `${note.scrollHeight + frameHeight}px`;
        note.style.minHeight = '';
        note.scrollTop = scrollTop;
      }
      lastWidth = note.clientWidth;
      lastText = text;
      mirror.style.width = `${lastWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight)}px`;
      const lineHeight = parseFloat(style.lineHeight);
      const existing = numberTrack.children.length;
      // Measure the last line only when it can affect the three-row minimum.
      const overMinimum = note.clientHeight >= lineHeight * 4;
      const measuredCount = lines.length < 3 && !overMinimum ? lines.length : lines.length - 1;
      while (mirror.children.length < measuredCount) appendText('span', '', '', mirror);
      while (mirror.children.length > measuredCount) mirror.lastElementChild.remove();
      for (let index = 0; index < measuredCount; index++) {
        const row = mirror.children[index], text = lines[index] + '\u200b';
        if (row.textContent !== text) row.textContent = text;
      }
      const heights = Array.from(mirror.children, line => line.getBoundingClientRect().height);
      const visibleRows = lines.length < 3 && !overMinimum ? Math.round(heights.reduce((sum, height) => sum + height, 0) / lineHeight) : 3;
      const numberCount = lines.length + Math.max(0, 3 - visibleRows);
      for (let index = existing; index < numberCount; index++) appendText('span', '', String(index + 1), numberTrack);
      while (numberTrack.children.length > numberCount) numberTrack.lastElementChild.remove();
      for (let index = 0; index < numberCount; index++) {
        const row = numberTrack.children[index], height = `${heights[index] ?? lineHeight}px`;
        if (row.style.height !== height) row.style.height = height;
      }
      syncScroll();
    };
    note.addEventListener('scroll', syncScroll, { passive: true });
    note.updateFormLines = updateLines;
    formResizeObserver.observe(note);
    return updateLines;
  }
  function renderBlock(parent, item, number, heading) {
    let el, markerLength = 0;
    if (item.kind === 'exercise') {
      const turn = current().turns[number - 1], form = formState(turn), locked = form.locked;
      const values = turn.formValues ||= {};
      el = document.createElement('div'); el.className = 'passage exercise'; el.dataset.blockId = item.id;
      const table = document.createElement('table');
      const header = table.createTHead().insertRow();
      ['题号', '输入 y', 'a', 'b', '输出 c'].forEach(label => appendText('th', '', label, header));
      const body = table.createTBody();
      for (const [row, input] of [['A', '83'], ['B', '84']]) {
        const tr = body.insertRow(); appendText('td', '', row, tr); appendText('td', '', input, tr);
        for (const column of ['a', 'b', 'c']) {
          const cell = tr.insertCell(), id = row + column;
          const answer = document.createElement('span');
          answer.className = 'exercise-answer';
          // This field shares its line with the cell's prose. A lone field
          // uses the cell's available width instead of the inline width.
          const inline = id === 'Bc';
          if (inline) {
            cell.append(document.createTextNode('约 '));
            cell.classList.add('exercise-inline-cell');
          }
          const field = document.createElement('input');
          field.type = 'text'; field.value = values[id] || ''; field.disabled = locked;
          field.setAttribute('aria-label', `${row} 的 ${column}`);
          field.dataset.clipboardSource = '{{text:' + id + '}}';
          const verdict = document.createElement('span');
          verdict.className = 'exercise-verdict';
          verdict.setAttribute('role', 'status');
          const updateVerdict = () => {
            const result = form.assessment?.fields?.[id];
            const active = result && turn.formInvalidations?.[id] !== form.assessment.id && result.value === field.value;
            verdict.hidden = !active;
            if (!active) {
              verdict.textContent = '';
              verdict.removeAttribute('title'); verdict.removeAttribute('aria-label');
              field.removeAttribute('aria-description');
              return;
            }
            const outcome = result.result ?? (result.correct === true ? 'correct' : result.correct === false ? 'incorrect' : 'uncertain');
            const [symbol, label] = outcome === 'correct' ? ['✓', '正确'] : outcome === 'incorrect' ? ['✕', '错误'] : ['?', '待核实'];
            const comment = typeof result.comment === 'string' ? result.comment : '';
            const detail = 'AI 判定：' + label + (comment.trim() ? '\n' + comment : '');
            verdict.textContent = symbol;
            verdict.style.width = exerciseVerdictWidths[symbol] + 'px';
            verdict.title = detail;
            verdict.setAttribute('aria-label', detail);
            field.setAttribute('aria-description', detail);
          };
          field.addEventListener('input', () => {
            values[id] = field.value;
            if (form.assessment?.fields?.[id] && field.value !== form.assessment.fields[id].value) {
              turn.formInvalidations ||= {};
              turn.formInvalidations[id] = form.assessment.id;
            }
            updateVerdict(); saveForm(turn);
          });
          answer.append(field, verdict);
          if (inline) {
            const inlineAnswer = document.createElement('span');
            inlineAnswer.className = 'exercise-answer-inline';
            inlineAnswer.append(answer);
            cell.append(inlineAnswer, document.createTextNode('（输出）'));
          } else cell.append(answer);
          updateVerdict();
        }
      }
      if (!initialExerciseFeedback.has(item)) {
        const widths = [2, 3, 4].map(column => Math.max(...Array.from(body.rows, row => {
          const mark = row.cells[column].querySelector('.exercise-verdict');
          return mark.hidden ? 0 : exerciseVerdictWidths[mark.textContent] + 7;
        })));
        initialExerciseFeedback.set(item, widths);
      }
      const feedbackWidths = initialExerciseFeedback.get(item);
      const widths = [88, 88, ...feedbackWidths.map(width => 344 / 3 + width)];
      const total = widths.reduce((sum, width) => sum + width);
      table.style.minWidth = total + 'px';
      widths.forEach((width, index) => { header.cells[index].style.width = 100 * width / total + '%'; });
      const tableViewport = document.createElement('div');
      tableViewport.className = 'exercise-table';
      tableViewport.appendChild(table);
      el.appendChild(tableViewport);
      const singleLabel = document.createElement('label'); singleLabel.className = 'exercise-label exercise-single-label';
      appendText('span', 'exercise-single-caption', '用一句话写出结论：', singleLabel);
      el.appendChild(singleLabel);
      const summary = document.createElement('input'); summary.type = 'text'; summary.className = 'exercise-single-full'; summary.value = values.summary || ''; summary.disabled = locked; summary.addEventListener('input', () => { values.summary = summary.value; saveForm(turn); }); singleLabel.appendChild(summary);
      const label = appendText('label', 'exercise-label', '解释为什么两个输出不同：', el);
      const multiline = document.createElement('span'); multiline.className = 'exercise-multiline';
      const numbers = document.createElement('span'); numbers.className = 'exercise-line-numbers'; numbers.setAttribute('aria-hidden', 'true');
      const note = document.createElement('textarea'); note.rows = 3; note.value = values.explain || ''; note.disabled = locked;
      const mirror = document.createElement('span'); mirror.className = 'exercise-line-mirror'; mirror.setAttribute('aria-hidden', 'true'); multiline.append(numbers, note, mirror); label.appendChild(multiline);
      const updateLines = mountMultilineAnswer(note, numbers, mirror);
      note.addEventListener('input', () => { values.explain = note.value; saveForm(turn); updateLines(); });
      for (const [type, id, title, options] of [['radio', 'choice', '哪一种情况发生了？', ['进一格', '没有进一格']], ['checkbox', 'check', '适用的操作：', ['先取模', '再取整']]]) {
        const group = document.createElement('div'); group.className = 'exercise-choice-line';
        group.setAttribute('role', 'group'); group.setAttribute('aria-label', title);
        group.append(document.createTextNode(title + ' '));
        for (const option of options) {
          const choice = document.createElement('label'), control = document.createElement('input');
          choice.className = 'exercise-choice exercise-choice-' + type;
          control.type = type; control.name = `${turn.id}-${id}`; control.disabled = locked;
          control.checked = type === 'radio' ? values[id] === option : Boolean(values[id]?.includes(option));
          control.addEventListener('change', () => {
            if (type === 'radio') values[id] = option;
            else { const checked = new Set(values[id] || []); control.checked ? checked.add(option) : checked.delete(option); values[id] = [...checked]; }
            saveForm(turn);
          });
          const glyph = document.createElement('span'); glyph.className = 'exercise-choice-glyph'; glyph.setAttribute('aria-hidden', 'true');
          if (type === 'checkbox') {
            const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
            const tick = document.createElementNS(svg.namespaceURI, 'path');
            svg.setAttribute('viewBox', '0 0 12 12'); tick.setAttribute('d', 'M2 6L5 9L10 2');
            svg.append(tick); glyph.append(svg);
          }
          choice.append(control, glyph, document.createTextNode(option));
          group.append(choice, document.createTextNode(' '));
        }
        el.appendChild(group);
      }
      const fileGroup = document.createElement('fieldset'); fileGroup.className = 'exercise-file-line';
      const choices = document.createElement('span'); choices.className = 'form-attachment-menu'; choices.hidden = true;
      choices.setAttribute('role', 'menu');
      const pick = document.createElement('button');
      pick.type = 'button'; pick.disabled = locked; pick.className = 'exercise-file-button';
      pick.dataset.formField = 'source-material'; pick.dataset.formPurpose = '核对题目的参考资料'; pick.dataset.formTurn = turn.id;
      pick.setAttribute('aria-label', '添加附件：' + pick.dataset.formPurpose);
      pick.setAttribute('aria-haspopup', 'menu');
      pick.setAttribute('aria-expanded', 'false');
      let index = -1;
      function outsideChoice(event) { if (!fileGroup.contains(event.target)) closeChoices(false); }
      function closeChoices(restoreFocus = false) {
        choices.hidden = true; pick.setAttribute('aria-expanded', 'false'); index = -1;
        if (dismissPracticeFileMenu === closeChoices) dismissPracticeFileMenu = null;
        document.removeEventListener('pointerdown', outsideChoice, true);
        if (restoreFocus) pick.focus({ preventScroll: true });
      }
      function openChoices(event) {
        if (locked) return;
        dismissPracticeFileMenu?.();
        choices.hidden = false; pick.setAttribute('aria-expanded', 'true');
        for (const item of choices.children) delete item.dataset.highlighted;
        const origin = pick.getBoundingClientRect();
        const fromPointer = event.type === 'contextmenu' || event.detail > 0;
        const x = fromPointer ? event.clientX : origin.left + origin.width / 2;
        const y = fromPointer ? event.clientY : origin.top + origin.height / 2;
        const size = choices.getBoundingClientRect();
        choices.style.left = Math.max(0, Math.min(x, innerWidth - size.width)) + 'px';
        choices.style.top = Math.max(0, Math.min(y + size.height <= innerHeight ? y : y - size.height, innerHeight - size.height)) + 'px';
        pick.focus({ preventScroll: true });
        dismissPracticeFileMenu = closeChoices;
        document.addEventListener('pointerdown', outsideChoice, true);
      }
      pick.addEventListener('click', event => choices.hidden ? openChoices(event) : closeChoices(true));
      pick.addEventListener('contextmenu', event => { event.preventDefault(); event.stopPropagation(); openChoices(event); });
      fileGroup.addEventListener('keydown', event => {
        if (choices.hidden) return;
        if (event.key === 'Escape') { event.preventDefault(); closeChoices(true); }
        else if (['ArrowDown', 'ArrowUp'].includes(event.key)) {
          event.preventDefault();
          const delta = event.key === 'ArrowDown' ? 1 : -1;
          index = ((index < 0 ? (delta > 0 ? -1 : 0) : index) + delta + choices.children.length) % choices.children.length;
          Array.from(choices.children).forEach((item, i) => i === index ? item.dataset.highlighted = 'true' : delete item.dataset.highlighted);
        } else if (['Enter', ' '].includes(event.key)) {
          event.preventDefault();
          if (index >= 0) choices.children[index].click();
        }
      });
      fileGroup.append(pick, choices);
      for (const [title, picker, help] of [['上传文件', 'form-file-input', '保存所选文件的内容快照。'], ['引用文件', 'form-path-file-input', '引用文件路径，按需读取当前内容。'], ['引用文件夹', 'form-folder-input', '引用文件夹路径，按需读取当前内容。']]) {
        const button = document.createElement('button');
        button.type = 'button'; button.textContent = title; button.title = help; button.disabled = locked;
        button.setAttribute('role', 'menuitem'); button.tabIndex = -1;
        button.addEventListener('click', () => { closeChoices(true); formAttachmentTarget = pick; formAttachmentOrigin = { sessionId: current().id, turnId: turn.id, fieldId: pick.dataset.formField, purpose: pick.dataset.formPurpose }; $(picker).click(); });
        choices.appendChild(button);
      }
      updateExerciseAttachment(pick, turn, form); el.appendChild(fileGroup);
      if (locked) {
        el.querySelectorAll('input, textarea, fieldset button').forEach(control => {
          control.disabled = false;
          if (control.matches('input[type=text], textarea')) control.readOnly = true;
          else control.setAttribute('aria-disabled', 'true');
        });
        const prompt = event => {
          const target = event.target.closest('input, textarea, fieldset button') ??
            event.target.closest('.exercise-choice')?.querySelector('input');
          if (!target || !el.contains(target) || !formState(turn).locked) return;
          if (target.closest('.exercise-choice')) {
            if (event.type === 'pointerdown' || event.type === 'click') {
              event.preventDefault(); event.stopImmediatePropagation(); $('reader').focus({ preventScroll: true });
            } else if (event.type === 'focusin') offerFormUnlock(turn, target);
            else if ([' ', 'Tab', 'ArrowLeft', 'ArrowRight'].includes(event.key) && !event.shiftKey) {
              event.preventDefault(); event.stopImmediatePropagation();
              if (event.key === ' ' || event.key === 'Tab') offerFormUnlock(turn, target, true);
            }
            return;
          }
          if (event.type === 'pointerdown') return;
          if (event.type !== 'focusin' && !target.readOnly) { event.preventDefault(); event.stopImmediatePropagation(); }
          offerFormUnlock(turn, target);
        };
        el.addEventListener('focusin', prompt);
        el.addEventListener('pointerdown', prompt, true);
        el.addEventListener('click', prompt, true);
        el.addEventListener('keydown', event => {
          if (event.target.closest('.exercise-choice') || event.key === 'Enter' || event.key === ' ') prompt(event);
        }, true);
      }
      el.addEventListener('keydown', event => practiceNavigation(event, el, turn));
      if (locked) appendText('small', 'exercise-locked', '已随下一条消息提交', el);
      else if (form.assessment) appendText('small', 'exercise-locked', '已根据 AI 判题重新开放，可修改后再次提交。', el);
      for (const target of sameSessionLinks.get(item.id) || []) el.appendChild(turnLink(target));
      parent.appendChild(el); return;
    }
    if (item.kind === 'heading') { el = document.createElement('div'); el.className = 'passage passage-heading'; el.setAttribute('role', 'button'); el.setAttribute('tabindex', '0'); el.dataset.headingId = item.id; const mark = document.createElement('span'); mark.className = 'heading-number'; mark.textContent = `[${number}:${heading}]`; markerLength = mark.textContent.length; el.append(mark); }
    else if (item.kind === 'math') { el = document.createElement('div'); el.className = 'passage formula'; try { katex.render(item.text, el, { displayMode: true, throwOnError: false, output: 'html' }); } catch { el.textContent = item.text; } if (item.number) appendText('span', 'formula-number', item.number, el); }
    else if (item.kind === 'image') { el = document.createElement('div'); el.className = 'passage'; const img = document.createElement('img'); img.src = item.src; img.alt = item.alt || ''; img.className = 'sample-image'; el.appendChild(img); }
    else { el = document.createElement('p'); el.className = 'passage'; }
    const related = state.sessions.filter(s => s.parent === current().id && s.source && (s.source.endBlockId || s.source.blockId) === item.id);
    const local = sameSessionLinks.get(item.id) || [];
    if (item.kind !== 'math' && item.kind !== 'image') {
      const placements = [], unresolved = [];
      for (const child of related) {
        const saved = child.source.endTextOffset;
        const offset = Number.isInteger(saved) ? saved - markerLength : legacyLinkOffset(item, child.source, markerLength);
        if (offset === null || offset < 0 || offset > item.text.length) unresolved.push(child);
        else placements.push({ link: branchLink(child), offset });
      }
      for (const target of local) {
        const saved = target.source.endTextOffset;
        const offset = Number.isInteger(saved) ? saved - markerLength : legacyLinkOffset(item, target.source, markerLength);
        if (offset !== null && offset >= 0 && offset <= item.text.length) placements.push({ link: turnLink(target), offset });
      }
      placements.sort((a, b) => a.offset - b.offset);
      let cursor = 0;
      for (const placement of placements) { el.appendChild(document.createTextNode(item.text.slice(cursor, placement.offset))); el.appendChild(placement.link); cursor = placement.offset; }
      el.appendChild(document.createTextNode(item.text.slice(cursor)));
      el.dataset.blockId = item.id; parent.appendChild(el);
      if (unresolved.length) { const box = document.createElement('div'); box.className = 'unresolved-associated'; box.dataset.linkFor = item.id; appendText('span', '', '来源位置待确认：', box); for (const child of unresolved) box.appendChild(branchLink(child)); parent.appendChild(box); }
      return;
    }
    for (const child of related) el.appendChild(branchLink(child));
    for (const target of local) el.appendChild(turnLink(target));
    el.dataset.blockId = item.id; parent.appendChild(el);
  }
  function headingLevel(item) { return Number.isInteger(item.level) && item.level > 0 ? item.level : 1; }
  function syncFoldVisibility(wrap, turn) {
    const elements = new Map(Array.from(wrap.querySelectorAll('[data-block-id]'), el => [el.dataset.blockId, el]));
    const ancestors = [];
    for (const item of turn.answer) {
      if (item.kind === 'heading') { const level = headingLevel(item); while (ancestors.length && ancestors.at(-1).level >= level) ancestors.pop(); }
      const hidden = ancestors.some(ancestor => ancestor.collapsed), el = elements.get(item.id);
      if (el) {
        el.hidden = hidden;
        const links = el.nextElementSibling; if (links?.dataset.linkFor === item.id) links.hidden = hidden;
        if (item.kind === 'heading') el.setAttribute('aria-expanded', String(!turn.collapsedSections?.[item.id]));
      }
      if (item.kind === 'heading') ancestors.push({ level: headingLevel(item), collapsed: Boolean(turn.collapsedSections?.[item.id]) });
    }
  }
  function renderTurn(turn, i) {
      const wrap = document.createElement('section'); wrap.className = 'turn'; wrap.dataset.turnId = turn.id;
      const prompt = document.createElement('div'); prompt.className = 'turn-prompt'; wrap.appendChild(prompt);
      appendText('div', 'turn-question', turn.question, prompt); const num = document.createElement('span'); num.className = 'turn-number'; num.textContent = `[${i + 1}]`;
      if (i === 0 && current().parent && current().source?.blockId && session(current().parent) && !(turn.references || []).some(ref => ref.sourceLocked)) {
        const origin = document.createElement('button'); origin.type = 'button'; origin.className = 'sent-origin'; origin.dataset.sourceSession = current().id;
        const sourceText = (current().source.quote || '提问出处').replace(/\s+/g, ' ').trim();
        origin.innerHTML = '引用：' + renderReferenceSummary(current().source.kind === 'math' && current().source.math ? '\\(' + current().source.math + '\\)' : sourceText); origin.title = sourceText; prompt.appendChild(origin);
      }
      if (turn.quote && !(i === 0 && current().parent && turn.quote === current().source?.quote)) quoteElement(prompt, '引用', turn.quote);
      for (const ref of turn.references || []) { const matches = state.sessions.filter(s => s.turns.some(t => t.answer.some(b => b.id === ref.blockId))); const origin = ref.sessionId ? session(ref.sessionId) : matches.length === 1 ? matches[0] : null; const target = origin && matches.some(s => s.id === origin.id) ? document.createElement('button') : document.createElement('div'); if (origin && target.tagName === 'BUTTON') { target.type = 'button'; target.className = 'sent-reference'; target.dataset.referenceSession = origin.id; target.dataset.referenceBlock = ref.blockId; if (Number.isInteger(ref.textOffset)) target.dataset.referenceOffset = ref.textOffset; } renderReferencePreview(target, ref, true); prompt.appendChild(target); if (ref.comment) appendText('p', 'passage', ref.comment, prompt); if (ref.attachments?.length) { const media = document.createElement('div'); media.className = 'attachment-list'; renderAttachments(media, ref.attachments); prompt.appendChild(media); } }
      if (turn.attachments?.length) { const media = document.createElement('div'); media.className = 'attachment-list'; renderAttachments(media, turn.attachments); prompt.appendChild(media); }
      appendText('div', 'time sent-time', '示例时间　发送', wrap);
      const rule = document.createElement('div'); rule.className = 'answer-rule answer-rule-start'; rule.appendChild(num); wrap.appendChild(rule);
      if (turn.demo) appendText('div', 'example-label', '示例答复 · 未连接 AI', wrap);
      let heading = 0; const ancestors = [];
      for (const item of turn.answer) {
        if (item.kind === 'heading') { heading++; const level = headingLevel(item); while (ancestors.length && ancestors.at(-1).level >= level) ancestors.pop(); }
        const before = wrap.children.length, hidden = ancestors.some(ancestor => ancestor.collapsed);
        renderBlock(wrap, item, i + 1, heading);
        const el = wrap.children[before], links = wrap.children[before + 1];
        if (el) { el.hidden = hidden; if (item.kind === 'heading') el.setAttribute('aria-expanded', String(!turn.collapsedSections?.[item.id])); }
        if (links?.dataset.linkFor === item.id) links.hidden = hidden;
        if (item.kind === 'heading') ancestors.push({ level: headingLevel(item), collapsed: Boolean(turn.collapsedSections?.[item.id]) });
      }
      for (const steer of turn.steers || []) {
        const activity = document.createElement('div'); activity.className = 'example-steer';
        appendText('div', '', '引导：' + (steer.question || '引用与附件'), activity);
        for (const ref of steer.references || []) { renderReferencePreview(activity, ref); if (ref.comment) appendText('div', '', ref.comment, activity); if (ref.attachments?.length) { const media = document.createElement('div'); media.className = 'attachment-list'; renderAttachments(media, ref.attachments); activity.appendChild(media); } }
        if (steer.attachments?.length) { const files = document.createElement('div'); files.className = 'attachment-list'; renderAttachments(files, steer.attachments); activity.appendChild(files); }
        wrap.appendChild(activity);
      }
      appendText('div', 'time reply-time', '示例时间　答复', wrap);
      const end = document.createElement('hr'); end.className = 'answer-rule answer-rule-end'; wrap.appendChild(end);
      return wrap;
  }
  function renderTranscript() {
    dismissPracticeFileMenu?.();
    dismissFormUnlock?.();
    indexSameSessionLinks();
    transcript.replaceChildren();
    const s = current();
    if (!s.turns.length && s.source) renderInitialSource(s);
    s.turns.forEach((turn, i) => transcript.appendChild(renderTurn(turn, i)));
    window.alignReadingMedia?.(transcript);
    $('session-title').textContent = s.title;
    $('back-source').disabled = !s.parent;
    $('child-sessions').disabled = !state.sessions.some(child => child.parent === s.id);
    $('child-menu').hidden = true;
    focusedBlock = null; $('bookmark-paragraph').disabled = true;
    renderComposerContext(); renderReferencesButton(); renderMainAttachments(); renderFollowups(); refreshReferenceClips();
  }
  function renderInitialSource(s) {
    const source = s.source, box = document.createElement('section'); box.className = 'initial-source';
    const header = document.createElement('div'); header.className = 'initial-source-heading';
    const origin = session(s.parent);
    if (origin) { const link = document.createElement('button'); link.type = 'button'; link.dataset.sourceSession = s.id; link.textContent = '提问出处 · ' + origin.title; header.appendChild(link); }
    else header.textContent = '提问出处';
    box.appendChild(header);
    if (source.kind === 'math' && source.math) {
      const formula = document.createElement('div'); formula.className = 'formula initial-source-formula';
      try { katex.render(source.math, formula, { displayMode: true, throwOnError: false, output: 'html' }); } catch { formula.textContent = source.math; }
      if (source.number) appendText('span', 'formula-number', source.number, formula);
      box.appendChild(formula);
    } else if (source.kind === 'math' && source.svg) {
      const formula = document.createElement('div'); formula.className = 'formula initial-source-formula';
      const img = document.createElement('img'); img.src = source.svg; img.alt = source.quote || '公式'; img.className = 'initial-source-math';
      img.addEventListener('error', () => { formula.textContent = source.quote || '公式'; }); formula.appendChild(img); box.appendChild(formula);
    } else if (source.kind === 'image' && source.src) {
      const img = document.createElement('img'); img.className = 'sample-image'; img.src = source.src; img.alt = source.quote || '图片';
      img.addEventListener('error', () => { img.replaceWith(document.createTextNode(source.quote || '图片')); }); box.appendChild(img);
    } else if (source.kind === 'table' && Array.isArray(source.table) && source.table.length) {
      const container = document.createElement('div'); container.className = 'initial-source-table'; const table = document.createElement('table');
      source.table.forEach((cells, rowIndex) => { const row = table.insertRow(); for (const cell of cells) appendText(rowIndex ? 'td' : 'th', '', cell, row); });
      container.appendChild(table); box.appendChild(container);
    } else appendText('div', 'initial-source-text', source.quote || '所选内容', box);
    transcript.appendChild(box);
  }
  function renderComposerContext() {
    const box = $('composer-context'); box.replaceChildren();
    const pending = state.pending && state.pending.parentId === state.active ? state.pending : null;
    box.hidden = !pending;
    if (pending) { const text = document.createElement('div'); text.className = 'context-text'; const strong = document.createElement('strong'); strong.textContent = pending.kind === 'branch' ? '新开追问型会话' : '引用到当前会话'; text.append(strong, document.createTextNode('　' + pending.quote)); if (pending.sourceKind === 'math') renderReferencePreview(text, { kind: 'math', quote: pending.quote, svg: pending.svg, large: pending.large }); box.appendChild(text); const cancel = document.createElement('button'); cancel.type = 'button'; cancel.textContent = '取消'; cancel.id = 'cancel-context'; box.appendChild(cancel); }
    composer.placeholder = pending && pending.kind === 'branch' ? '写下追问；发送后创建追问会话……' : '继续当前会话……';
  }
  let composerDraftConversation, composerDraftIsBranch;
  const editorContext = setupActiveSource(current, ['main.tex', 'qa.md']);
  function setComposer() {
    editorContext.render();
    $('mention-menu').hidden = true;
    const pending = state.pending && state.pending.parentId === state.active ? state.pending : null;
    const isBranch = pending?.kind === 'branch';
    const draft = (isBranch ? pending.draft : current().draft) || '';
    if (composerDraftConversation !== undefined &&
        (composerDraftConversation !== state.active || composerDraftIsBranch !== isBranch)) loadComposerDraft(composer, draft);
    else composer.value = draft;
    composerDraftConversation = state.active;
    composerDraftIsBranch = isBranch;
    renderModelChoices();
    renderComposerContext(); renderReferencesButton(); renderMainAttachments(); renderFollowups();
  }
  const steeringHandoff = '引导已保存，等待当前任务交接。';
  const convertedSteeringHandoff = '排队消息已转为引导，等待当前任务交接。';
  function renderFollowups() {
    const active = running.has(current().id), blocked = state.pending?.kind === 'branch';
    $('enqueue').disabled = !active || blocked;
    $('steer').disabled = !active || blocked || !current().turns.length;
    $('conversation-model').disabled = $('conversation-effort').disabled = active;
    $('send').disabled = active || pendingFileReads > 0;
    $('demo-running-status').hidden = !active;
    $('demo-running').textContent = active ? '结束当前模拟轮' : '模拟运行';
    $('demo-running').setAttribute('aria-pressed', String(active));
    const box = $('followup-queue'), items = state.followups?.[current().id] || [];
    const status = $('status'), turnId = current().turns.at(-1)?.id;
    if ((status.textContent === steeringHandoff || status.textContent === convertedSteeringHandoff) &&
        (!active || !items.some(item => item.kind === 'steer' && item.turnId === turnId &&
          (item.state === 'pending' || item.state === 'dispatching')))) status.textContent = '';
    box.replaceChildren(); box.hidden = !items.length;
    if (items.length) {
      const header = document.createElement('div'); header.className = 'followup-header';
      appendText('span', '', state.pausedFollowups?.[current().id] ? '待处理消息 · 已暂停' : '待处理消息', header);
      if (state.pausedFollowups?.[current().id] && items.some(item => item.kind !== 'steer' && (!item.state || item.state === 'pending'))) {
        const resume = document.createElement('button'); resume.type = 'button'; resume.textContent = '继续排队';
        resume.addEventListener('click', () => { const id = current().id; state.pausedFollowups[id] = false; if (!save()) { state.pausedFollowups[id] = true; return; } if (!running.has(id)) dispatchFollowup(); renderFollowups(); });
        header.appendChild(resume);
      }
      box.appendChild(header);
    }
    for (const item of items) {
      const row = document.createElement('div'); row.className = 'followup-row';
      const needsReview = item.state === 'unknown' || item.state === 'failed';
      const phase = { unknown: '结果未知', failed: '失败', dispatching: '发送中' }[item.state] || '等待';
      const steering = item.kind === 'steer';
      appendText('span', 'followup-kind', `${steering ? '引导' : '排队'} · ${phase}`, row);
      const text = document.createElement('input'); text.value = item.question; text.setAttribute('aria-label', '编辑排队消息'); text.readOnly = needsReview || steering;
      text.addEventListener('change', () => { const before = item.question; item.question = text.value; if (!save()) { item.question = before; text.value = before; } });
      const remove = document.createElement('button'); remove.type = 'button'; remove.textContent = '×'; remove.setAttribute('aria-label', '移除排队消息');
      remove.addEventListener('click', () => { const index = items.indexOf(item); items.splice(index, 1); if (!save()) { items.splice(index, 0, item); return; } renderFollowups(); });
      if (needsReview) {
        const retry = document.createElement('button'); retry.type = 'button'; retry.textContent = '重试';
        retry.addEventListener('click', () => {
          const before = { ...item };
          item.state = 'pending'; item.kind = 'queue';
          delete item.turnId;
          if (!save()) { Object.keys(item).forEach(key => delete item[key]); Object.assign(item, before); return; }
          renderFollowups();
        });
        row.append(text, retry, remove); box.appendChild(row); continue;
      }
      if (steering) { row.append(text); box.appendChild(row); continue; }
      const move = (offset) => { const index = items.indexOf(item), next = index + offset, neighbor = items[next]; if (!neighbor || (neighbor.state && neighbor.state !== 'pending')) return; [items[index], items[next]] = [items[next], items[index]]; if (!save()) { [items[index], items[next]] = [items[next], items[index]]; return; } renderFollowups(); };
      const up = document.createElement('button'); up.type = 'button'; up.textContent = '↑'; up.setAttribute('aria-label', '上移排队消息'); up.disabled = items.indexOf(item) === 0; up.addEventListener('click', () => move(-1));
      const down = document.createElement('button'); down.type = 'button'; down.textContent = '↓'; down.setAttribute('aria-label', '下移排队消息'); down.disabled = items.indexOf(item) === items.length - 1; down.addEventListener('click', () => move(1));
      row.append(text, up, down);
      if (active && current().turns.length) {
        const convert = document.createElement('button'); convert.type = 'button'; convert.textContent = '转为引导';
        convert.addEventListener('click', () => {
          const before = JSON.stringify(state);
          const turn = current().turns.at(-1);
          if (!turn) return;
          items.splice(items.indexOf(item), 1);
          items.push({ ...item, kind: 'steer', state: 'pending', turnId: turn.id });
          if (!save()) { state = JSON.parse(before); return; }
          startMockSteer(current().id, item.id);
          $('status').textContent = convertedSteeringHandoff;
        });
        row.append(convert);
      }
      row.append(remove); box.appendChild(row);
    }
  }
  function startMockSteer(sessionId, itemId) {
    const item = state.followups[sessionId].find(entry => entry.id === itemId);
    item.state = 'dispatching';
    if (!save()) { item.state = 'pending'; renderFollowups(); return; }
    const token = Symbol();
    mockSteers.set(itemId, token);
    renderFollowups();
    setTimeout(() => {
      if (mockSteers.get(itemId) !== token) return;
      acceptMockSteers(sessionId, itemId);
    }, 240);
  }
  function acceptMockSteers(sessionId, itemId) {
    const items = state.followups?.[sessionId] || [];
    const pending = items.filter(item => item.kind === 'steer' && item.state === 'dispatching' && (!itemId || item.id === itemId));
    if (!running.has(sessionId) || !pending.length) return;
    const before = JSON.stringify(state);
    for (const item of pending) {
      mockSteers.delete(item.id);
      const turn = session(sessionId)?.turns.find(entry => entry.id === item.turnId);
      if (!turn) { item.state = 'failed'; continue; }
      (turn.steers ||= []).push(item);
      items.splice(items.indexOf(item), 1);
    }
    if (!save()) { state = JSON.parse(before); return; }
    if (state.active === sessionId) { renderTranscript(); renderFollowups(); }
  }
  function submitFollowup(queued) {
    if (!running.has(current().id) || state.pending?.kind === 'branch' || pendingFileReads) return;
    const refs = ensureSession(current()).references, selected = pendingReferences(current()).filter(ref => ref.selected !== false), files = mainAttachments().filter(file => file.selected !== false);
    const question = composer.value.trim(); if (!question && !selected.length && !files.length) { composer.focus(); return; }
    if (!queued && !current().turns.length) { $('status').textContent = '没有可引导的模拟轮次。'; return; }
    const before = JSON.stringify(state), item = { id: uid(), activeSource: editorContext.selected(), question, references: structuredClone(selected), attachments: structuredClone(files) };
    current().references = refs.filter(ref => ref.sourceLocked || ref.selected === false); current().references.filter(ref => ref.sourceLocked && ref.selected !== false).forEach(ref => { ref.selected = false; }); current().attachments = current().attachments.filter(file => file.selected === false); current().draft = '';
    if (!queued) Object.assign(item, { kind: 'steer', state: 'pending', turnId: current().turns.at(-1).id });
    state.followups ||= {};
    (state.followups[current().id] ||= []).push(item);
    if (!save()) { state = JSON.parse(before); $('status').textContent = '无法保存，输入内容已保留。'; return; }
    composer.value = ''; setComposer();
    if (!queued) startMockSteer(current().id, item.id);
    $('status').textContent = queued ? '已加入示例队列；可修改或移除。' : steeringHandoff;
  }
  $('steer').addEventListener('click', () => submitFollowup(false));
  $('enqueue').addEventListener('click', () => submitFollowup(true));
  function dispatchFollowup() {
    const id = current().id, items = state.followups?.[id] || [];
    if (state.pausedFollowups?.[id] || !items.length || items.some(item => item.state && item.state !== 'pending')) { running.delete(id); return false; }
    const item = items.shift(), formResponses = current().turns.filter(turn => turn.formValues && !formState(turn).locked).map(turn => ({ turnId: turn.id, values: structuredClone(turn.formValues) })), formAssessment = gradeDemo(item.question, formResponses);
    const previousPauses = state.pausedFollowups;
    const paused = Boolean(formAssessment) && pausePendingFollowups(id);
    current().turns.push({ ...item, formResponses, formAssessment, answer: formAssessment ? [block('paragraph', '示例判题已标在原表格中；这只是原型预设结果。')] : demoAnswer(item.question, ''), demo: true });
    if (!save()) {
      current().turns.pop(); items.unshift(item); running.delete(id);
      if (paused) state.pausedFollowups = previousPauses;
      return false;
    }
    if (paused) running.delete(id); else running.add(id);
    renderTranscript();
    $('status').textContent = paused ? gradePausedMessage : '示例队列已发送一条；未连接 AI。';
    return true;
  }
  $('demo-stop').addEventListener('click', () => {
    const id = current().id;
    running.delete(id);
    for (const item of state.followups?.[id] || []) if (item.kind === 'steer') {
      mockSteers.delete(item.id);
      if (item.state === 'dispatching') item.state = 'unknown';
      else if (item.state === 'pending') item.state = 'failed';
    }
    state.pausedFollowups[id] = true;
    if (save()) { $('status').textContent = '模拟已中止；待处理消息已暂停。'; renderFollowups(); }
  });
  $('demo-running').addEventListener('click', () => {
    const id = current().id;
    if (!running.has(id)) {
      if (pendingFormUnlock) dismissFormUnlock?.();
      running.add(id); $('status').textContent = '';
    }
    else {
      acceptMockSteers(id);
      if (!dispatchFollowup()) $('status').textContent = state.pausedFollowups?.[id] ? '模拟运行已结束；队列仍处于暂停状态。' : '模拟运行已结束。';
    }
    renderFollowups();
  });
  function navigate(id, position) {
    if (!session(id)) return;
    cancelReaderPosition();
    if (id === state.active && !position) { closeMap(); return; }
    setAnswerMarking(false); persistCurrent(); state.active = id; state.selected = id; state.pending = state.pendingBySession?.[id] || null; currentSelection = null;
    const viewport = current().viewport || 0;
    $('selection-tools').hidden = true; closeMap(); renderTranscript(); setComposer();
    if (position) jumpToAnchor(position); else queueReaderPosition(() => { reader.scrollTop = viewport; }); save();
  }
  function unfoldFor(target, blockId) {
    if (!target || !blockId) return;
    for (const turn of target.turns) {
      const ancestors = [];
      for (const item of turn.answer) {
        if (item.kind === 'heading') { const level = headingLevel(item); while (ancestors.length && ancestors.at(-1).level >= level) ancestors.pop(); }
        if (item.id === blockId) { if (turn.collapsedSections) for (const heading of ancestors) turn.collapsedSections[heading.id] = false; return; }
        if (item.kind === 'heading') ancestors.push(item);
      }
    }
  }
  function parentSource(target) {
    if (!target || !target.parent) return;
    const source = target.source || {};
    unfoldFor(session(target.parent), source.blockId);
    $('status').textContent = '';
    navigate(target.parent, { blockId: source.blockId, textOffset: source.textOffset, center: true, successMessage: '已定位提问出处。' });
  }
  function blockContext(el) {
    if (!el?.dataset.blockId) return null;
    const id = el.dataset.blockId; let item, before = '', after = '';
    for (const turn of current().turns) { const idx = turn.answer.findIndex(b => b.id === id); if (idx < 0) continue; item = turn.answer[idx]; before = [...turn.answer.slice(0, idx)].reverse().find(b => b.kind === 'paragraph')?.text || ''; after = turn.answer.slice(idx + 1).find(b => b.kind === 'paragraph')?.text || ''; break; }
    if (!item) return null;
    if (item.kind === 'math') return { blockId: id, kind: 'math', quote: item.number ? '公式 ' + item.number : '公式附近：' + [before.slice(-70), after.slice(0, 70)].filter(Boolean).join(' … '), svg: item.svg || formulaAssets[item.text], math: item.text, number: item.number, large: item.large };
    if (item.kind === 'image') return { blockId: id, kind: 'image', quote: item.alt || [before.slice(-80), after.slice(0, 80)].filter(Boolean).join(' … ') || '图片', src: item.src };
    if (item.kind === 'exercise') { const table = el.querySelector('table'); return { blockId: id, kind: 'table', quote: '表格', table: table ? Array.from(table.rows, row => Array.from(row.cells, cell => cell.querySelector('input,textarea,select')?.value ?? cell.textContent.trim())) : [] }; }
    return { blockId: id, kind: 'text', quote: item.text };
  }
  function selectionInfo() {
    const sel = window.getSelection(); if (!sel || sel.isCollapsed || !sel.rangeCount) return null;
    const range = sel.getRangeAt(0); if (!transcript.contains(range.commonAncestorContainer)) return null;
    const element = range.startContainer.nodeType === Node.ELEMENT_NODE ? range.startContainer : range.startContainer.parentElement;
    const source = element && element.closest('[data-block-id]'); if (!source) return null;
    const context = blockContext(source); if (!context) return null; if (context.kind === 'math' || context.kind === 'image') return { ...context, rect: source.getBoundingClientRect() };
    const quote = textWithoutLinks(range.cloneContents()).trim(); if (!quote) return null;
    let textOffset;
    if (!source.classList.contains('formula') && source.contains(range.startContainer)) { const prefix = document.createRange(); prefix.selectNodeContents(source); prefix.setEnd(range.startContainer, range.startOffset); textOffset = textWithoutLinks(prefix.cloneContents()).length; }
    const endElement = range.endContainer.nodeType === Node.ELEMENT_NODE ? range.endContainer : range.endContainer.parentElement;
    const endBlock = endElement?.closest('[data-block-id]');
    let endTextOffset;
    if (endBlock && !endBlock.classList.contains('formula') && endBlock.contains(range.endContainer)) { const prefix = document.createRange(); prefix.selectNodeContents(endBlock); prefix.setEnd(range.endContainer, range.endOffset); endTextOffset = textWithoutLinks(prefix.cloneContents()).length; }
    return { ...context, ...(context.kind === 'table' ? { kind: 'text', table: undefined } : {}), quote, textOffset, endBlockId: endBlock?.dataset.blockId, endTextOffset, rect: range.getBoundingClientRect() };
  }
  function showSelection() {
    const info = selectionInfo(); if (!info) { $('selection-tools').hidden = true; return; }
    currentSelection = {...info,selected:true};
    const end=getSelection().getRangeAt(0).endContainer,cell=(end.nodeType===Node.ELEMENT_NODE?end:end.parentElement)?.closest('td,th');
    currentParagraph=paragraphContext(transcript.querySelector('[data-block-id="'+CSS.escape(info.endBlockId||info.blockId)+'"]'),cell);
    const tools = $('selection-tools'); tools.hidden = false;
    requestAnimationFrame(() => { const width = tools.offsetWidth, height = tools.offsetHeight; tools.style.left = Math.max(6, Math.min(innerWidth - width - 6, info.rect.left)) + 'px'; tools.style.top = Math.max(55, Math.min(innerHeight - height - 6, info.rect.top - height - 6)) + 'px'; });
  }
  function setPending(kind) {
    if (!currentSelection) return;
    if (kind === 'annotate') { if (currentSelection.selected) addReference(currentSelection, true); else { $('context-menu').hidden = true; $('selection-tools').hidden = true; setAnswerMarking(true); } return; }
    persistCurrent();
    const previous = JSON.stringify(state), parent = current(), context = currentSelection;
    const source = { blockId: context.blockId, endBlockId: context.endBlockId, endTextOffset: context.endTextOffset, textOffset: context.textOffset, quote: context.quote, kind: context.kind, svg: context.svg, src: context.src, math: context.math, number: context.number, large: context.large, table: context.table };
    const origin = { id: uid(), sessionId: parent.id, ...source, sourceLocked: true, comment: '', selected: true, attachments: [] };
    const child = { id: uid(), title: Array.from(context.quote || '追问').slice(0, 16).join(''), parent: parent.id, source, draft: '', references: [origin], attachments: [], turns: [], model: sessionModel(parent), effort: sessionEffort(parent) };
    state.sessions.push(child);
    if (!save()) { state = JSON.parse(previous); return; }
    $('selection-tools').hidden = true; $('context-menu').hidden = true; window.getSelection()?.removeAllRanges();
    navigate(child.id); composer.focus(); $('status').textContent = '追问来源已加入引用，可继续填写问题。';
  }
  function renderReferencesButton() { $('references-toggle').textContent = '引用 · ' + pendingReferences(current()).length; }
  function renderReferenceEditor() { const ref = ensureSession(current()).references.find(r => r.id === editingReference); if (!ref) return; const preview = $('reference-preview'); preview.replaceChildren(); renderReferencePreview(preview, ref); $('reference-comment').value = ref.comment || ''; const media = $('reference-attachments'); media.replaceChildren(); renderAttachments(media, ref.attachments, 'reference', ref.id); }
  function openReference(id) { editingReference = id; if ($('references-panel').open) $('references-panel').close(); renderReferenceEditor(); $('reference-editor').showModal(); $('reference-comment').focus(); }
  function addReference(context, edit = true) {
    const refs = ensureSession(current()).references; const ref = { id: uid(), sessionId: state.active, blockId: context.blockId, textOffset: context.textOffset, endBlockId: context.endBlockId, endTextOffset: context.endTextOffset, quote: context.quote, kind: context.kind || 'text', svg: context.svg, src: context.src, math: context.math, number: context.number, large: context.large, comment: '', selected: true, attachments: [] };
    refs.push(ref); if (!saveReferences()) { refs.pop(); return; } $('selection-tools').hidden = true; $('context-menu').hidden = true; window.getSelection()?.removeAllRanges(); renderReferencesButton(); if(edit)openReference(ref.id);
  }
  function contextParagraphText(context) {
    if(!context)return '';
    if(context.cell)return tableCellClipboardText(context.cell);
    const item=current().turns.flatMap(turn=>turn.answer||[]).find(block=>block.id===context.blockId);if(!item)return '';
    if(item.kind==='math')return '$$\n'+item.text+'\n$$';
    if(item.kind==='image')return item.alt||context.quote||'图片';
    if(item.kind==='exercise')return (context.table||[]).map(row=>row.join('\t')).join('\n');
    return item.text||'';
  }
  function tableCellClipboardText(cell) {
    return textWithoutLinks(cell, true).trim();
  }
  function paragraphContext(block, cell) {
    const context = blockContext(block);
    if (context && cell) context.cell = cell;
    return context;
  }
  async function copyContextText(text){
    if(!text)return;
    try{await navigator.clipboard.writeText(text);$('status').textContent='已复制。';}
    catch{const box=document.createElement('textarea');box.value=text;box.style.cssText='position:fixed;left:-9999px;top:0';document.body.appendChild(box);box.select();let copied=false;try{copied=document.execCommand('copy');}finally{box.remove();}$('status').textContent=copied?'已复制。':'无法访问剪贴板，请使用键盘复制。';}
    $('context-menu').hidden=true;$('selection-tools').hidden=true;
  }
  function renderReferenceList() {
    const list = $('references-list'); list.replaceChildren(); const refs = pendingReferences(current());
    if (!refs.length) { appendText('p', 'bookmarks-empty', '还没有引用。选择内容后可添加。', list); return; }
    refs.forEach((ref, i) => { const row = document.createElement('section'); row.className = 'reference-row'; const head = document.createElement('div'); head.className = 'reference-head'; const check = document.createElement('input'); check.type = 'checkbox'; check.checked = ref.selected !== false; check.dataset.referenceSelected = ref.id; check.setAttribute('aria-label', '携带引用 ' + (i + 1)); head.appendChild(check); appendText('span', '', ref.sourceLocked ? '追问来源' : '引用 ' + (i + 1), head); const edit = document.createElement('button'); edit.type = 'button'; edit.dataset.referenceEdit = ref.id; edit.textContent = '编辑'; head.appendChild(edit); const remove = document.createElement('button'); remove.type = 'button'; remove.dataset.referenceRemove = ref.id; remove.textContent = '删除'; if (ref.sourceLocked) { remove.disabled = true; remove.title = '追问来源暂不可删除'; } head.appendChild(remove); row.appendChild(head); renderReferencePreview(row, ref); if (ref.comment) appendText('div', '', ref.comment, row); renderAttachments(row, ref.attachments); list.appendChild(row); });
  }
  function mainAttachments() { const pending = state.pending?.kind === 'branch' && state.pending.parentId === state.active ? state.pending : null; if (pending) { pending.attachments ||= []; return pending.attachments; } return ensureSession(current()).attachments; }
  function attachmentBatches(attachments) {
    const batches = new Map();
    for (const row of attachmentGroups(attachments)) {
      const id = row.files[0].batchId || row.files[0].id;
      if (!batches.has(id)) batches.set(id, []);
      batches.get(id).push(...row.files);
    }
    return batches;
  }
  function renderMainAttachments() {
    const box = $('attachment-list'), attachments = mainAttachments();
    const offset = box.scrollTop;
    box.replaceChildren();
    for (const [id, files] of attachmentBatches(attachments)) {
      const batch = document.createElement('section'); batch.className = 'attachment-batch';
      const check = document.createElement('input'); check.type = 'checkbox'; check.checked = files.every(file => file.selected !== false);
      check.dataset.attachmentSelected = id;
      check.setAttribute('aria-label', '携带附件 ' + (files.length === 1 ? files[0].name : files.length + ' 项'));
      const contents = document.createElement('div'); contents.className = 'attachment-batch-files';
      renderAttachments(contents, files, 'main');
      batch.append(check, contents); box.appendChild(batch);
    }
    box.scrollTop = offset;
    if (!attachments.length) appendText('p', 'bookmarks-empty', '还没有附件。', box);
    $('attachments-toggle').textContent = '附件 · ' + attachmentGroups(attachments).length;
    refreshExerciseAttachments();
  }
  function pathReference(name, kind) {
    const id = uid();
    return kind === 'directory'
      ? { id, name, path: name + '/', directory: name + '/', attachmentGroup: id, referenceKind: kind }
      : { id, name, path: name, referenceKind: kind };
  }
  function addPathReferences(names, kind, formOrigin = null) {
    const target = mainAttachments(), added = names.map(name => pathReference(name, kind));
    if (added.length > 1) { const batchId = uid(); added.forEach(item => { item.batchId = batchId; }); }
    if (formOrigin) added.forEach(item => { item.formOrigin = formOrigin; });
    target.push(...added);
    if (!saveDraft()) { target.splice(target.length - added.length, added.length); return; }
    renderMainAttachments(); $('status').textContent = '已添加路径引用示例；原型不能读取本机路径。';
  }
  const projectFileDropType = 'application/x-texeed-project-file';
  const mentionExamples = [
    { path: 'main.tex', kind: 'file', sample: '\\documentclass{article}\n\\begin{document}\n示例项目。\n\\end{document}\n' },
    { path: 'chapters/', kind: 'directory' },
    { path: 'chapters/introduction.tex', kind: 'file', sample: '\\section{引言}\n这是项目里的示例章节。\n' }
  ];
  let mentionSelection = 0, mentionHistoryInput = false;
  const mentionUndo = new Map();
  function mentionQuery() {
    const before = composer.value.slice(0, composer.selectionStart), match = before.match(/(?:^|[\s([])@([^\s@]*)$/);
    return match ? { start: before.length - match[1].length - 1, query: match[1].toLowerCase() } : null;
  }
  function showMentions() {
    const menu = $('mention-menu'), query = mentionQuery(); menu.replaceChildren();
    if (!query) { menu.hidden = true; return; }
    const items = mentionExamples.filter(item => item.path.toLowerCase().includes(query.query));
    if (!items.length) { menu.hidden = true; return; }
    mentionSelection = Math.min(mentionSelection, items.length - 1);
    items.forEach((item, index) => {
      const button = document.createElement('button'); button.type = 'button'; button.textContent = item.path;
      button.setAttribute('role', 'option'); button.setAttribute('aria-selected', String(index === mentionSelection));
      button.draggable = true;
      button.addEventListener('dragstart', event => {
        event.dataTransfer.setData(projectFileDropType, item.path);
        event.dataTransfer.effectAllowed = 'copy';
      });
      button.addEventListener('click', () => insertMention(item)); menu.appendChild(button);
    });
    menu.hidden = false;
  }
  function insertMention(item) {
    const query = mentionQuery(); if (!query) return;
    const token = '@' + item.path, end = composer.selectionStart;
    composer.setRangeText(token + ' ', query.start, end, 'end');
    const target = mainAttachments(), name = item.kind === 'directory' ? item.path.replace(/\/$/, '') : item.path;
    const undoKey = state.active + (state.pending?.kind === 'branch' ? ':branch' : ''); mentionUndo.set(undoKey, (mentionUndo.get(undoKey) || []).filter(old => old.mentionToken !== token));
    target.push({...pathReference(name,item.kind),mentionToken:token});
    composer.dispatchEvent(new Event('input', { bubbles: true })); renderMainAttachments(); $('mention-menu').hidden = true; composer.focus();
  }
  function mentionCount(text, token) { let count = 0, position = 0; while ((position = text.indexOf(token, position)) >= 0) { const end = position + token.length; if ((position === 0 || /[\s([]/.test(text[position - 1])) && (end === text.length || /[\s,.)\]]/.test(text[end]))) count++; position = end; } return count; }
  function reconcileMentions(attachments, stash) {
    const groups = new Map(); for (const item of attachments) if (item.mentionToken) { const group = groups.get(item.mentionToken) || []; group.push(item); groups.set(item.mentionToken, group); }
    const removed = []; for (const [token, group] of groups) removed.push(...group.slice(mentionCount(composer.value, token)));
    if (removed.length) { stash.push(...removed); attachments.splice(0, attachments.length, ...attachments.filter(item => !removed.includes(item))); }
    for (let i = stash.length - 1; i >= 0; i--) { const item = stash[i], needed = mentionCount(composer.value, item.mentionToken) - attachments.filter(existing => existing.mentionToken === item.mentionToken).length; if (needed <= 0) continue; if (mentionHistoryInput) attachments.push(item); stash.splice(i, 1); }
    return removed.length > 0 || attachments.some(item => item.mentionToken);
  }
  async function appendFiles(files, referenceId, formOrigin = null) {
    const originSession = state.active;
    const ref = referenceId ? ensureSession(current()).references.find(r => r.id === referenceId) : null; if (referenceId && !ref) return;
    const target = ref ? (ref.attachments ||= []) : mainAttachments();
    const staged = [], skipped = [], directoryGroups = new Map();
    const skipUnreadableFiles = !ref && !formOrigin;
    pendingFileReads++; $('send').disabled = true; $('status').textContent = '正在读取附件。';
    const batchId = !ref && files.length > 1 ? uid() : null;
    try {
      for (const entry of files) {
        let attachment;
        if (entry.referenceKind) {
          attachment = pathReference(entry.name,entry.referenceKind);
        } else {
          const file = entry.file || entry;
          if (skipUnreadableFiles && file.size === 0) {
            skipped.push('已跳过空文件 ' + file.name);
            continue;
          }
          let data;
          try {
            data = await new Promise((resolve, reject) => {
              const reader = new FileReader(); reader.onload = () => resolve(reader.result);
              reader.onerror = () => reject(reader.error); reader.readAsDataURL(file);
            });
          } catch (error) {
            if (!skipUnreadableFiles) throw error;
            skipped.push('无法读取 ' + file.name);
            continue;
          }
          const path = (entry.path || file.webkitRelativePath || file.name).replaceAll('\\', '/');
          const directory = path.includes('/') ? path.split('/')[0] + '/' : '';
          if (directory && !directoryGroups.has(directory)) directoryGroups.set(directory, uid());
          attachment = { id: uid(), name: file.name, path, type: file.type, size: file.size, data };
          if (directory) Object.assign(attachment, {directory, attachmentGroup:directoryGroups.get(directory)});
        }
        if (formOrigin) attachment.formOrigin = formOrigin;
        if (batchId) attachment.batchId = batchId;
        staged.push(attachment);
      }
      const notice = skipped.length ? ' ' + skipped.slice(0, 10).join('；') +
        (skipped.length > 10 ? '；另有 ' + (skipped.length - 10) + ' 项未添加。' : '。') : '';
      if (!staged.length) {
        $('status').textContent = '没有可添加的文件或文件夹。' + notice;
        return;
      }
      if (ref && !session(originSession)?.references?.includes(ref)) throw new Error('reference removed');
      target.push(...staged);
      const moved = state.active !== originSession;
      if (!(moved ? save() : ref ? saveReferences() : saveDraft())) throw new Error('storage');
      if (moved) {
        localStorage.removeItem(referencesKey(originSession)); localStorage.removeItem(draftKey(originSession));
      } else if (ref) renderReferenceEditor();
      else renderMainAttachments();
      $('status').textContent = (staged.some(attachment => attachment.referenceKind === 'directory')
        ? '已保存文件夹路径引用示例。原型无法重新读取本机文件夹。'
        : '附件已保存在此浏览器的示例会话中。') + notice;
    }
    catch { for (const file of staged) { const i = target.indexOf(file); if (i >= 0) target.splice(i, 1); } $('status').textContent = '无法保存附件；文件可能超过浏览器存储容量。'; }
    finally { pendingFileReads--; $('send').disabled = pendingFileReads > 0 || running.has(current().id); }
  }
  function demoAnswer(question, quote) {
    const subject = (question + ' ' + (quote || '')).toLowerCase();
    if (/例|比如|举/.test(subject)) return [block('paragraph', '示例：若先用整数模 5 作为简单模型，可以把 7 与 2 看作同一个余数类。这里仅演示追问的呈现方式，不能替代对原问题的实际推导。'), block('math', '7 \\equiv 2 \\pmod{5}')];
    if (/公式|多项式|环|结构|条件|为什么/.test(subject)) return [block('paragraph', '这里可以先区分符号代表的对象，以及它在这个具体推导中起到的作用。需要核实的细节应结合原文和完整上下文回答。'), block('paragraph', '这是预设示例答复，并没有调用模型。你可以继续输入问题，或再选中这段答复创建下一层追问。')];
    return [block('paragraph', '这是用于体验交互的预设示例答复，没有连接 AI，也不会对你的问题进行真实推理。'), block('paragraph', '你可以继续当前会话、选中此处创建更深一层的追问，或者返回上层继续阅读。')];
  }
  function send() {
    if (running.has(current().id)) return;
    if (pendingFileReads) { $('status').textContent = '请等待附件读取完成。'; return; }
    const question = composer.value.trim(); const refs = ensureSession(current()).references; const selected = pendingReferences(current()).filter(ref => ref.selected !== false); const pendingFiles = mainAttachments();
    const files = pendingFiles.filter(file => file.selected !== false), retainedFiles = pendingFiles.filter(file => file.selected === false);
    const openForms = current().turns.filter(turn => turn.formValues && !formState(turn).locked), hasFormValues = openForms.some(turn => Object.values(turn.formValues).some(value => Array.isArray(value) ? value.length : value !== '' && value != null));
    if (!question && !selected.length && !files.length && !hasFormValues) { composer.focus(); return; }
    if (pendingFormUnlock) dismissFormUnlock?.();
    const pending = state.pending && state.pending.parentId === state.active ? state.pending : null;
    const hadInitialSource = !current().turns.length && Boolean(current().source);
    const previousState = JSON.stringify(state);
    const previousSessionId = state.active;
    const activeSource = editorContext.selected();
    const sentReferences = JSON.parse(JSON.stringify(selected)), sentAttachments = JSON.parse(JSON.stringify(files));
    const formResponses = openForms.map(turn => ({ turnId: turn.id, values: structuredClone(turn.formValues) }));
    const formAssessment = gradeDemo(question, formResponses);
    current().references = refs.filter(ref => ref.sourceLocked || ref.selected === false);
    current().references.filter(ref => ref.sourceLocked && ref.selected !== false).forEach(ref => { ref.selected = false; });
    const branching = pending && pending.kind === 'branch';
    let gradingPaused = false;
    if (branching) {
      const parent = current();
      const child = { id: uid(), title: (question || selected[0]?.comment || '追问').slice(0, 36), parent: parent.id, source: { blockId: pending.blockId, endBlockId: pending.endBlockId, endTextOffset: pending.endTextOffset, textOffset: pending.sourceTextOffset, quote: pending.quote, kind: pending.sourceKind, svg: pending.svg, src: pending.src }, draft: '', references: [], attachments: retainedFiles, turns: [], model: sessionModel(parent), effort: sessionEffort(parent) };
      if (state.pendingBySession) delete state.pendingBySession[parent.id]; state.sessions.push(child); state.active = child.id; state.selected = child.id; state.pending = null;
      child.turns.push({ id: uid(), question, activeSource, references: sentReferences, attachments: sentAttachments, answer: demoAnswer(question, pending.quote), demo: true });
    } else {
      gradingPaused = Boolean(formAssessment) && pausePendingFollowups(current().id);
      current().turns.push({ id: uid(), activeSource, question: question || (hasFormValues ? '已提交填写内容' : ''), references: sentReferences, attachments: sentAttachments, formResponses, formAssessment, quote: pending && pending.kind === 'quote' ? pending.quote : '', answer: formAssessment ? [block('paragraph', '示例判题已标在原表格中；这只是原型预设结果。')] : demoAnswer(question, pending && pending.quote), demo: true });
      current().draft = ''; current().attachments = retainedFiles; state.pending = null;
    }
    if (!save()) { state = JSON.parse(previousState); $('status').textContent = '无法保存本次问题，输入内容已保留。'; composer.focus(); return; }
    mentionUndo.delete(previousSessionId); mentionUndo.delete(previousSessionId + ':branch'); mentionHistoryInput = false;
    if (branching) { try { localStorage.removeItem(draftKey(previousSessionId)); localStorage.removeItem(referencesKey(previousSessionId)); } catch { /* The sent snapshot has already been saved. */ } }
    if (!branching) loadComposerDraft(composer, '');
    if (branching || hadInitialSource || formResponses.length || formAssessment) renderTranscript(); else { refreshLocalSources(sentReferences); transcript.appendChild(renderTurn(current().turns.at(-1), current().turns.length - 1)); refreshReferenceClips(); } setComposer();
    const start = transcript.lastElementChild.querySelector('.answer-rule-start');
    queueReaderPosition(() => { if (start?.isConnected) reader.scrollTop += start.getBoundingClientRect().top - reader.getBoundingClientRect().top - 13; });
    $('status').textContent = gradingPaused ? gradePausedMessage : '已保存示例问题和附件；下方是预设答复，未连接 AI。';
  }
  function openBookmark(candidate) {
    if (!candidate) return;
    bookmarkCandidate = { sessionId: state.active, blockId: candidate.blockId, textOffset: candidate.textOffset, quote: candidate.quote };
    $('selection-tools').hidden = true; window.getSelection()?.removeAllRanges(); $('bookmark-quote').textContent = candidate.quote;
    $('bookmark-name').value = candidate.quote.replace(/\s+/g, ' ').slice(0, 20);
    $('bookmark-error').hidden = true; $('bookmark-dialog').showModal(); $('bookmark-name').focus(); $('bookmark-name').select();
  }
  function renderBookmarks() {
    const list = $('bookmarks-list'); list.replaceChildren();
    if (!state.bookmarks.length) { appendText('p', 'bookmarks-empty', '还没有书签。选中文字或点击段落后可以添加。', list); return; }
    for (const bookmark of state.bookmarks) {
      const row = document.createElement('div'); row.className = 'bookmark-row';
      const open = document.createElement('button'); open.type = 'button'; open.className = 'bookmark-open'; open.dataset.bookmarkOpen = bookmark.id;
      appendText('span', '', bookmark.label, open); appendText('small', '', session(bookmark.sessionId)?.title || '未找到的会话', open); row.appendChild(open);
      const remove = document.createElement('button'); remove.type = 'button'; remove.className = 'bookmark-delete'; remove.dataset.bookmarkDelete = bookmark.id; remove.textContent = '删除'; remove.setAttribute('aria-label', '删除书签 ' + bookmark.label); row.appendChild(remove); list.appendChild(row);
    }
  }
  function setBookmarksOpen(open) { $('bookmarks-panel').hidden = !open; $('bookmarks-toggle').setAttribute('aria-expanded', String(open)); if (open) renderBookmarks(); }
  function goBookmark(bookmark) {
    const target = session(bookmark.sessionId); if (!target) { $('status').textContent = '该书签的会话不可用。'; return; }
    const exists = target.turns.some(turn => turn.answer.some(item => item.id === bookmark.blockId));
    if (!exists) { $('status').textContent = '书签原文不可用。'; return; }
    unfoldFor(target, bookmark.blockId); setBookmarksOpen(false);
    navigate(bookmark.sessionId, { blockId: bookmark.blockId, textOffset: bookmark.textOffset, lineY: 18, offset: -18 });
    $('status').textContent = '已跳转到书签：' + bookmark.label;
  }
  function makeNode(s, visited = new Set()) {
    visited.add(s.id);
    const branch = document.createElement('div'); branch.className = 'tree-node';
    const node = document.createElement('button'); node.type = 'button'; node.className = 'node-card'; node.dataset.nodeId = s.id; node.setAttribute('aria-current', String(s.id === state.selected));
    appendText('span', 'node-title', s.title, node); appendText('span', 'node-meta', s.parent ? `${s.turns.length} 轮讨论` : '主会话', node); branch.appendChild(node);
    const children = state.sessions.filter(other => other.parent === s.id && !visited.has(other.id));
    if (children.length) { const wrap = document.createElement('div'); wrap.className = 'tree-children'; for (const child of children) { const container = document.createElement('div'); container.className = 'tree-child'; container.appendChild(makeNode(child, new Set(visited))); wrap.appendChild(container); } branch.appendChild(wrap); }
    return branch;
  }
  function mapDetails() {
    const s = session(state.selected) || current(), box = $('map-detail'); box.replaceChildren();
    const parent = s.parent ? session(s.parent) : null; const turn = parent?.turns.findIndex(t => t.answer.some(b => b.id === s.source?.blockId));
    appendText('span', '', s.parent ? '来自「' + (parent?.title || '上层会话') + '」' + (turn >= 0 ? ` · 第 ${turn + 1} 轮回答` : '') + '：' + (s.source?.quote || '') : '主会话', box);
    const open = document.createElement('button'); open.type = 'button'; open.dataset.mapOpen = s.id; open.textContent = '打开会话'; box.appendChild(open);
    if (s.parent) { const source = document.createElement('button'); source.type = 'button'; source.dataset.mapSource = s.id; source.textContent = '查看提问出处'; box.appendChild(source); }
  }
  function renderMap() { $('map-tree').replaceChildren(); let root = session(state.relationAnchor) || current(); const visited = new Set(); while (root.parent && session(root.parent) && !visited.has(root.parent)) { visited.add(root.id); root = session(root.parent); } $('map-tree').appendChild(makeNode(root)); mapDetails(); }
  function showRelations(open) {
    mapOpen = open;
    state.relationVisible = open;
    $('conversation-view').hidden = open;
    $('relation-map').hidden = !open;
    $('map-toggle').setAttribute('aria-expanded', String(open));
    $('conversation-tab').classList.toggle('active', !open);
    $('relation-tab').classList.toggle('active', open);
  }
  function openMap(fresh = true) {
    persistCurrent();
    if (fresh || !state.relationAnchor) { state.relationAnchor = state.active; state.selected = state.active; }
    $('relation-tab-wrap').hidden = false;
    $('selection-tools').hidden = true;
    showRelations(true);
    renderMap();
    save();
  }
  function closeMap() { showRelations(false); }
  function restoreRelation() {
    if (!session(state.relationAnchor)) delete state.relationAnchor;
    $('relation-tab-wrap').hidden = !state.relationAnchor;
    showRelations(Boolean(state.relationAnchor && state.relationVisible));
    if (mapOpen) renderMap();
  }
  function selectConversationTab() { closeMap(); save(); }
  $('map-toggle').addEventListener('click', () => openMap()); $('map-close').addEventListener('click', selectConversationTab);
  $('conversation-tab').addEventListener('click', selectConversationTab); $('relation-tab').addEventListener('click', () => openMap(false));
  $('relation-tab-close').addEventListener('click', () => { delete state.relationAnchor; restoreRelation(); save(); });
  $('new-conversation').addEventListener('click', () => { persistCurrent(); trimBlankSessions(); let blank = state.sessions.find(isBlankSession); if (!blank) { blank = { id: uid(), title: '新对话', parent: null, source: null, draft: '', turns: [], references: [], attachments: [], model: defaultModel(), effort: defaultEffort() }; state.sessions.push(blank); } navigate(blank.id); save(); });
  for (const [id, key] of [['conversation-model', 'model'], ['conversation-effort', 'effort']]) $(id).addEventListener('change', () => {
    const target = current(), selected = $(id).value, previous = { model: target.model, effort: target.effort };
    const model = key === 'model' ? selected : sessionModel(target);
    if (!fixtureModels.some(([value]) => model === value)) { renderModelChoices(); return; }
    if (key === 'model') target.effort = prototypeComposerModels.effortAfterModelChange(model, sessionEffort(target));
    else if (!prototypeComposerModels.effortOptions(model).some(([value]) => selected === value)) { renderModelChoices(); return; }
    target[key] = selected;
    if (!save()) Object.assign(target, previous);
    renderModelChoices();
  });
  $('back-source').addEventListener('click', () => parentSource(current()));
  function showDownstream(open) {
    const menu = $('child-menu'), button = $('child-sessions');
    if (open) {
      menu.replaceChildren();
      for (const child of state.sessions.filter(s => s.parent === current().id)) {
        const choice = document.createElement('button');
        choice.type = 'button'; choice.textContent = child.title; choice.title = child.title;
        choice.addEventListener('click', () => { showDownstream(false); navigate(child.id); });
        menu.appendChild(choice);
      }
    }
    menu.hidden = !open || !menu.childElementCount;
    button.setAttribute('aria-expanded', String(!menu.hidden));
  }
  $('child-sessions').addEventListener('click', () => showDownstream($('child-menu').hidden));
  document.addEventListener('pointerdown', event => { if (!event.target.closest('#child-menu, #child-sessions')) showDownstream(false); });
  document.addEventListener('keydown', event => { if (event.key === 'Escape' && !$('child-menu').hidden) { showDownstream(false); $('child-sessions').focus(); } });
  function selectedCopy() {
    if (currentSelection?.kind === 'math' && currentSelection.math) return '$$\n' + currentSelection.math + '\n$$';
    if (currentSelection?.kind === 'table') {
      const table = transcript.querySelector('[data-block-id="' + CSS.escape(currentSelection.blockId) + '"] table');
      const cells = Array.from(table?.rows || []).flatMap(row => Array.from(row.cells, tableCellClipboardText)).filter(Boolean);
      return cells.length ? cells.join('\n') + '\n' : '';
    }
    return currentSelection?.quote || '';
  }
  $('selection-tools').addEventListener('pointerdown', e => e.preventDefault()); $('selection-annotate').addEventListener('click',()=>setPending('annotate'));$('selection-branch').addEventListener('click', () => setPending('branch')); $('selection-bookmark').addEventListener('click', () => openBookmark(currentSelection));$('selection-copy').addEventListener('click',()=>copyContextText(selectedCopy()));$('selection-copy-paragraph').addEventListener('click',()=>copyContextText(contextParagraphText(currentParagraph)));
  $('context-menu').addEventListener('pointerdown', e => e.preventDefault()); $('context-annotate').addEventListener('click',()=>setPending('annotate'));$('context-stop-marking').addEventListener('click',()=>{ $('context-menu').hidden = true; setAnswerMarking(false); });$('context-branch').addEventListener('click', () => { $('context-menu').hidden = true; setPending('branch'); }); $('context-bookmark').addEventListener('click', () => { $('context-menu').hidden = true; openBookmark(currentSelection); });$('context-copy').addEventListener('click',()=>copyContextText(selectedCopy()));$('context-copy-paragraph').addEventListener('click',()=>copyContextText(contextParagraphText(currentParagraph)));
  reader.addEventListener('contextmenu', e => {
    const el = e.target.closest('[data-block-id]');
    if (!el || e.target.closest('input,textarea,select')) return;
    const sel = window.getSelection();
    if (sel?.rangeCount && !sel.isCollapsed &&
        !Array.from(sel.getRangeAt(0).getClientRects()).some(rect => e.clientX >= rect.left && e.clientX <= rect.right && e.clientY >= rect.top && e.clientY <= rect.bottom)) {
      sel.removeAllRanges();
    }
    const selection = selectionInfo();
    currentParagraph = paragraphContext(el, e.target.closest('td,th'));
    const selected = !!selection && (selection.blockId === el.dataset.blockId || selection.endBlockId === el.dataset.blockId);
    currentSelection = selected ? {...selection, selected:true} : currentParagraph && {...currentParagraph, selected:currentParagraph.kind !== 'text'};
    if (!currentSelection) return;
    e.preventDefault();
    $('selection-tools').hidden = true;
    const menu = $('context-menu');
    $('context-stop-marking').hidden = !answerMarking;
    $('context-copy').disabled = !currentSelection.selected;
    menu.hidden = false;
    requestAnimationFrame(() => {
      menu.style.left = Math.max(6, Math.min(innerWidth - menu.offsetWidth - 6, e.clientX)) + 'px';
      menu.style.top = Math.max(55, Math.min(innerHeight - menu.offsetHeight - 6, e.clientY)) + 'px';
    });
  });
  $('bookmark-paragraph').addEventListener('click', () => openBookmark(focusedBlock));
  $('bookmarks-toggle').addEventListener('click', () => { if (mapOpen) closeMap(); setBookmarksOpen($('bookmarks-panel').hidden); }); $('bookmarks-close').addEventListener('click', () => setBookmarksOpen(false));
  $('bookmark-cancel').addEventListener('click', () => $('bookmark-dialog').close());
  $('bookmark-save').addEventListener('click', () => { const label = $('bookmark-name').value.trim(); if (!label) { $('bookmark-error').textContent = '请填写书签名称。'; $('bookmark-error').hidden = false; $('bookmark-name').focus(); return; } if (!bookmarkCandidate) return; const bookmark = { id: uid(), ...bookmarkCandidate, label }; state.bookmarks.push(bookmark); if (!save()) { state.bookmarks.pop(); $('bookmark-error').textContent = '无法保存书签，请重试。'; $('bookmark-error').hidden = false; return; } $('bookmark-dialog').close(); bookmarkCandidate = null; $('status').textContent = '已保存书签：' + label; if (!$('bookmarks-panel').hidden) renderBookmarks(); });
  $('bookmarks-list').addEventListener('click', e => { const openId = e.target.closest('[data-bookmark-open]')?.dataset.bookmarkOpen; if (openId) { const bookmark = state.bookmarks.find(item => item.id === openId); if (bookmark) goBookmark(bookmark); return; } const deleteId = e.target.closest('[data-bookmark-delete]')?.dataset.bookmarkDelete; if (!deleteId) return; const index = state.bookmarks.findIndex(item => item.id === deleteId); if (index < 0) return; const removed = state.bookmarks.splice(index, 1)[0]; if (!save()) { state.bookmarks.splice(index, 0, removed); return; } renderBookmarks(); $('status').textContent = '已删除书签：' + removed.label; });
  $('references-toggle').addEventListener('click', () => { renderReferenceList(); $('references-panel').showModal(); }); $('references-close').addEventListener('click', () => $('references-panel').close());
  $('attachments-toggle').addEventListener('click', () => { $('attachments-panel').showModal(); renderMainAttachments(); });
  $('attachments-panel').addEventListener('close', renderMainAttachments);
  $('attachments-close').addEventListener('click', () => $('attachments-panel').close());
  $('references-list').addEventListener('click', e => { const edit = e.target.closest('[data-reference-edit]')?.dataset.referenceEdit; if (edit) { openReference(edit); return; } const remove = e.target.closest('[data-reference-remove]')?.dataset.referenceRemove; if (!remove) return; const refs = ensureSession(current()).references, index = refs.findIndex(r => r.id === remove); if (index < 0 || refs[index].sourceLocked) return; const old = refs.splice(index, 1)[0]; if (!saveReferences()) { refs.splice(index, 0, old); return; } renderReferenceList(); renderReferencesButton(); });
  $('references-list').addEventListener('change', e => { const id = e.target.dataset.referenceSelected; const ref = ensureSession(current()).references.find(r => r.id === id); if (ref) { const old = ref.selected; ref.selected = e.target.checked; if (!saveReferences()) { ref.selected = old; e.target.checked = old !== false; } } });
  $('reference-comment').addEventListener('input', () => { const ref = ensureSession(current()).references.find(r => r.id === editingReference); if (ref) { ref.comment = $('reference-comment').value; saveReferences(); } });
  const macShortcuts = /Mac|iPhone|iPad/.test(navigator.userAgentData?.platform || navigator.platform);
  $('reference-confirm').title = '保存并关闭浮窗\nCtrl+Enter';
  $('reference-comment').addEventListener('keydown', e => {
    if (e.key === 'Enter' && (e.ctrlKey || (macShortcuts && e.metaKey)) && !e.shiftKey && !e.altKey && !e.isComposing) {
      e.preventDefault();
      if (!e.repeat) $('reference-confirm').click();
    }
  });
  $('reference-confirm').addEventListener('click', () => { if (!saveReferences()) return; $('reference-editor').close(); editingReference = null; $('status').textContent = '引用已加入待发区；尚未请求 AI。'; }); $('reference-close').addEventListener('click', () => { $('reference-editor').close(); editingReference = null; });
  $('reference-attach').addEventListener('click', () => $('reference-file-input').click()); $('reference-file-input').addEventListener('change', e => { const files = Array.from(e.target.files || []); e.target.value = ''; if (files.length) appendFiles(files, editingReference); });
  function removeAttachment(e) { const button = e.target.closest('[data-attachment-remove]'); if (!button) return; const ref = button.dataset.attachmentScope === 'reference' ? ensureSession(current()).references.find(r => r.id === button.dataset.referenceId) : null; const target = ref ? ref.attachments : mainAttachments(); const group = attachmentGroups(target).find(item => item.files[0].id === button.dataset.attachmentRemove); if (!group) return; const previous = target.slice(), removing = new Set(group.files); target.splice(0, target.length, ...target.filter(file => !removing.has(file))); if (!(ref ? saveReferences() : saveDraft())) { target.splice(0, target.length, ...previous); return; } if (ref) renderReferenceEditor(); else renderMainAttachments(); }
  $('attachment-list').addEventListener('click', removeAttachment); $('reference-attachments').addEventListener('click', removeAttachment);
  $('attachment-list').addEventListener('change', e => {
    const key = e.target.dataset.attachmentSelected;
    const files = key && attachmentBatches(mainAttachments()).get(key);
    if (!files) return;
    const previous = files.map(file => file.selected);
    files.forEach(file => { file.selected = e.target.checked; });
    if (!saveDraft()) {
      files.forEach((file, index) => { file.selected = previous[index]; });
      e.target.checked = files.every(file => file.selected !== false);
    }
    refreshExerciseAttachments();
  });
  function pasteImages(e, referenceId) {
    const image = Array.from(e.clipboardData?.files || []).find(file => file.type.startsWith('image/'));
    if (!image) return;
    e.preventDefault(); appendFiles([image], referenceId);
  }
  function transferAttachments(data) {
    const files = Array.from(data.files || []), unused = new Set(files), rows = [];
    for (const item of Array.from(data.items || [])) {
      if (item.kind !== 'file') continue;
      let entry = null;
      try { entry = item.webkitGetAsEntry?.(); } catch { /* This transfer only exposed files. */ }
      if (entry?.isDirectory) {
        rows.push({name:entry.name,referenceKind:'directory'});
        const placeholder = files.find(file => unused.has(file) && file.name === entry.name && file.size === 0);
        unused.delete(placeholder);
        continue;
      }
      const file = item.getAsFile?.();
      const match = file && (unused.has(file) ? file : files.find(candidate => unused.has(candidate) &&
        candidate.name === file.name && candidate.type === file.type && candidate.size === file.size));
      if (match || file && !files.length) {
        rows.push(match || file); unused.delete(match);
      }
    }
    return [...rows, ...unused];
  }
  function pasteMain(e) {
    const data = e.clipboardData;
    if (!data) return;
    const files = transferAttachments(data);
    if (files.length) { e.preventDefault(); appendFiles(files); }
    else if (Array.from(data.types || []).includes('Files')) {
      e.preventDefault(); $('status').textContent = '浏览器无法读取粘贴的文件或文件夹，请使用添加附件。';
    }
  }
  composer.addEventListener('paste', pasteMain); $('reference-comment').addEventListener('paste', e => pasteImages(e, editingReference));
  function hasAttachmentDrag(data) {
    return Array.from(data?.types || []).some(type => type === 'Files' || type === projectFileDropType);
  }
  composer.addEventListener('dragover', e => { if (hasAttachmentDrag(e.dataTransfer)) { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; } });
  composer.addEventListener('drop', e => {
    const data = e.dataTransfer;
    if (!hasAttachmentDrag(data)) return;
    e.preventDefault();
    const projectPath = data.getData(projectFileDropType);
    const item = mentionExamples.find(example => example.path === projectPath);
    const files = !item ? transferAttachments(data) : item.kind === 'directory' || e.shiftKey
      ? [{ name: item.path.replace(/\/$/, ''), referenceKind: item.kind }]
      : [new File([item.sample], item.path.split('/').at(-1), { type: 'text/plain' })];
    if (files.length) appendFiles(files);
  });
  function toggleAttachmentMenu() {
    const open = $('attach-menu').hidden;
    $('attach-menu').hidden = !open;
    $('attach-toggle').setAttribute('aria-expanded', String(open));
  }
  $('attach-toggle').addEventListener('click', toggleAttachmentMenu);
  $('attach-toggle').addEventListener('contextmenu', event => {
    event.preventDefault(); toggleAttachmentMenu();
  });
  $('attach-files').addEventListener('click', () => { $('attach-menu').hidden = true; $('file-input').click(); }); $('attach-path-file').addEventListener('click', () => { $('attach-menu').hidden = true; $('path-file-input').click(); }); $('attach-folder').addEventListener('click', () => { $('attach-menu').hidden = true; $('folder-input').click(); });
  $('file-input').addEventListener('change', e => { const files = Array.from(e.target.files || []); e.target.value = ''; if (files.length) appendFiles(files); });
  $('path-file-input').addEventListener('change', e => { const files = Array.from(e.target.files || []); e.target.value = ''; if (files.length) addPathReferences(files.map(file => file.name), 'file'); });
  $('folder-input').addEventListener('change', e => { const files = Array.from(e.target.files || []); e.target.value = ''; if (files.length) addPathReferences([...new Set(files.map(file => file.webkitRelativePath.split('/')[0]))], 'directory'); else $('status').textContent = '浏览器无法选择空文件夹，或选择已取消。'; });
  function finishPracticeFilePicker() {
    const origin = formAttachmentOrigin, target = formAttachmentTarget;
    formAttachmentOrigin = null; formAttachmentTarget = null;
    if (origin?.sessionId === state.active && target?.isConnected) target.focus({ preventScroll: true });
    return origin;
  }
  for (const key of ['form-file-input', 'form-path-file-input', 'form-folder-input']) {
    $(key).addEventListener('cancel', finishPracticeFilePicker);
  }
  $('form-file-input').addEventListener('change', e => { const files = Array.from(e.target.files || []), origin = finishPracticeFilePicker(); e.target.value = ''; if (origin?.sessionId !== state.active) { $('status').textContent = '会话已切换，请在原会话重新选择文件。'; return; } if (files.length) appendFiles(files, null, origin); });
  $('form-path-file-input').addEventListener('change', e => { const files = Array.from(e.target.files || []), origin = finishPracticeFilePicker(); e.target.value = ''; if (origin?.sessionId !== state.active) { $('status').textContent = '会话已切换，请在原会话重新选择文件。'; return; } if (files.length) addPathReferences(files.map(file => file.name), 'file', origin); });
  $('form-folder-input').addEventListener('change', e => { const files = Array.from(e.target.files || []), origin = finishPracticeFilePicker(); e.target.value = ''; if (origin?.sessionId !== state.active) { $('status').textContent = '会话已切换，请在原会话重新选择文件夹。'; return; } if (files.length) addPathReferences([...new Set(files.map(file => file.webkitRelativePath.split('/')[0]))], 'directory', origin); });
  if (!('webkitdirectory' in $('folder-input'))) { $('attach-folder').disabled = true; $('attach-folder').textContent = '引用文件夹（浏览器不支持）'; }
  $('demo-assets').addEventListener('click', () => { const turn = { id: uid(), question: '图文交互示例', answer: demoAssetBlocks(), demo: true }; current().turns.push(turn); if (!save()) { current().turns.pop(); return; } transcript.appendChild(renderTurn(turn, current().turns.length - 1)); queueReaderPosition(() => { reader.scrollTop = reader.scrollHeight; }); $('status').textContent = '已添加图文示例；右键公式或图片可操作。'; });
  $('demo-forms').addEventListener('click', () => { const turn = { id: uid(), question: '给我出几道可以填写的题。', answer: [block('heading', '什么时候进一格？'), block('paragraph', '填写下表，再说明两个相邻输入的输出为什么不同。'), { id: uid(), kind: 'exercise', text: '' }], demo: true }; current().turns.push(turn); if (!save()) { current().turns.pop(); return; } renderTranscript(); queueReaderPosition(() => { reader.scrollTop = reader.scrollHeight; }); $('status').textContent = '填写示例已添加；发送下一条消息后锁定。'; });
  reader.addEventListener('pointerup', e => { if (answerMarking && e.button === 0) { const element = e.target.closest('[data-block-id]'); const target = element?.classList.contains('formula') ? blockContext(element) : null; const selection = selectionInfo() || target; if (selection) { currentSelection = {...selection, selected:true}; addReference(currentSelection, true); } return; } showSelection(); }); reader.addEventListener('keyup', showSelection);
  reader.addEventListener('scroll', () => { if (!mapOpen) { current().viewport = reader.scrollTop; try { localStorage.setItem(viewportKey(state.active), String(reader.scrollTop)); } catch { $('status').textContent = '当前浏览器无法保存视口位置。'; } } }, { passive: true });
  for (const name of ['wheel', 'pointerdown', 'touchstart']) reader.addEventListener(name, cancelReaderPosition, { passive: true });
  document.addEventListener('keydown', event => {
    if (event.key === 'Tab' || (['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'PageUp', 'PageDown', 'Home', 'End', ' '].includes(event.key) &&
        !event.target.closest?.('input, textarea, select, [contenteditable]:not([contenteditable="false"])'))) cancelReaderPosition();
  }, true);
  document.addEventListener('visibilitychange', () => { if (document.hidden) cancelReaderPosition(); });
  window.addEventListener('pagehide', cancelReaderPosition);
  function toggleHeading(target) { const heading = target.closest('[data-heading-id]'); if (!heading || window.getSelection()?.toString().trim()) return; const section = heading.closest('.turn'), turnIndex = Array.from(transcript.children).indexOf(section); const turn = current().turns[turnIndex]; if (!turn) return; const collapsed = heading.getAttribute('aria-expanded') === 'true'; turn.collapsedSections ||= {}; turn.collapsedSections[heading.dataset.headingId] = collapsed; syncFoldVisibility(section, turn); save(); }
  transcript.addEventListener('click', e => { const turnId = e.target.closest('[data-open-turn]')?.dataset.openTurn; if (turnId) { cancelReaderPosition(); const turn = transcript.querySelector('[data-turn-id="' + CSS.escape(turnId) + '"]'); if (turn) turn.scrollIntoView({block:'center'}); else $('status').textContent = '无法定位目标轮次。'; return; } const id = e.target.closest('[data-open-session]')?.dataset.openSession; if (id) { navigate(id); return; } const source = e.target.closest('[data-source-session]')?.dataset.sourceSession; if (source) { parentSource(session(source)); return; } const reference = e.target.closest('[data-reference-session]'); if (reference) { const target = session(reference.dataset.referenceSession); if (!target) { $('status').textContent = '无法定位引用出处。'; return; } const blockId = reference.dataset.referenceBlock; unfoldFor(target, blockId); const offset = reference.dataset.referenceOffset; navigate(target.id, { blockId, textOffset: offset === undefined ? undefined : Number(offset), center: true }); return; } const el = e.target.closest('[data-block-id]'); if (el && !window.getSelection()?.toString().trim()) { transcript.querySelector('.focused-passage')?.classList.remove('focused-passage'); el.classList.add('focused-passage'); focusedBlock = blockContext(el); $('bookmark-paragraph').disabled = false; } toggleHeading(e.target); });
  transcript.addEventListener('keydown', e => { if ((e.key === 'Enter' || e.key === ' ') && e.target.matches('[data-heading-id]')) { e.preventDefault(); toggleHeading(e.target); } });
  transcript.addEventListener('keydown', turnNavigation);
  $('composer-context').addEventListener('click', e => { if (e.target.id !== 'cancel-context') return; if (state.pending?.kind === 'branch') state.pending = null; else state.pending = null; setComposer(); save(); });
  composer.addEventListener('beforeinput', e => { mentionHistoryInput = e.inputType === 'historyUndo' || e.inputType === 'historyRedo'; });
  composer.addEventListener('input', () => { if (state.pending?.kind === 'branch' && state.pending.parentId === state.active) state.pending.draft = composer.value; else current().draft = composer.value; const attachments = mainAttachments(), key = state.active + (state.pending?.kind === 'branch' ? ':branch' : ''), stash = mentionUndo.get(key) || []; const changed = reconcileMentions(attachments, stash); mentionUndo.set(key, stash); mentionHistoryInput = false; if (changed) renderMainAttachments(); saveDraft(); showMentions(); });
  composer.addEventListener('keydown', e => { const menu = $('mention-menu'); if (!menu.hidden && !e.ctrlKey && !e.shiftKey && !e.altKey && !e.metaKey) { const buttons = [...menu.querySelectorAll('button')]; if (e.key === 'Escape') { e.preventDefault(); menu.hidden = true; return; } if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); mentionSelection = Math.max(0, Math.min(buttons.length - 1, mentionSelection + (e.key === 'ArrowDown' ? 1 : -1))); buttons.forEach((button, index) => button.setAttribute('aria-selected', String(index === mentionSelection))); return; } if (e.key === 'Enter' || e.key === 'Tab') { e.preventDefault(); buttons[mentionSelection]?.click(); return; } } if (e.key === 'Enter' && (e.ctrlKey || (macShortcuts && e.metaKey))) { e.preventDefault(); send(); } }); $('send').addEventListener('click', send);
  $('map-tree').addEventListener('click', e => { const id = e.target.closest('[data-node-id]')?.dataset.nodeId; if (!id) return; state.selected = id; $('map-tree').querySelectorAll('[data-node-id]').forEach(node => node.setAttribute('aria-current', String(node.dataset.nodeId === id))); mapDetails(); save(); });
  $('map-tree').addEventListener('dblclick', e => { const id = e.target.closest('[data-node-id]')?.dataset.nodeId; if (id) navigate(id); });
  $('map-tree').addEventListener('keydown', e => { const id = e.target.closest('[data-node-id]')?.dataset.nodeId; if (id && e.key === 'Enter') { e.preventDefault(); navigate(id); } });
  $('map-detail').addEventListener('click', e => { const id = e.target.closest('[data-map-open]')?.dataset.mapOpen; if (id) navigate(id); const sourceId = e.target.closest('[data-map-source]')?.dataset.mapSource; if (sourceId) parentSource(session(sourceId)); });
  window.addEventListener('beforeunload', persistCurrent);
  document.addEventListener('copy', e => { const selection = window.getSelection(); if (!selection?.rangeCount || selection.isCollapsed || !e.clipboardData) return; const range = selection.getRangeAt(0); const folder = node => (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement)?.closest('.folder-path'); const start = folder(range.startContainer), end = folder(range.endContainer); if (start && start === end) { e.clipboardData.setData('text/plain', selection.toString().replace(/[\r\n]/g, '')); e.preventDefault(); return; } if (!transcript.contains(range.commonAncestorContainer)) return; const fragment = range.cloneContents(), inLink = node => (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement)?.closest('.associated'); if (!fragment.querySelector?.('.associated, .unresolved-associated') && !inLink(range.startContainer) && !inLink(range.endContainer)) return; const copied = inLink(range.commonAncestorContainer) ? '' : textWithoutLinks(fragment); e.clipboardData.setData('text/plain', copied); e.preventDefault(); });
  document.addEventListener('pointerdown', e => { if (!e.target.closest('#selection-tools') && !reader.contains(e.target)) $('selection-tools').hidden = true; if (!e.target.closest('#context-menu')) $('context-menu').hidden = true; if (answerMarking && !e.target.closest('#reader,#context-menu,#reference-editor')) setAnswerMarking(false); });
  document.addEventListener('keydown', e => { if (answerMarking && e.key === 'Escape') { setAnswerMarking(false); e.preventDefault(); } });
  window.branchDemo = {
    getState: () => JSON.parse(JSON.stringify(state)),
    setState: next => { mockSteers.clear(); cancelReaderPosition(); for (const s of state.sessions) localStorage.removeItem(draftKey(s.id)); state = JSON.parse(JSON.stringify(next)); state.bookmarks ||= []; restoreRelation(); renderTranscript(); setComposer(); reader.scrollTop = 0; save(); },
    reset: () => { mockSteers.clear(); cancelReaderPosition(); for (const s of state.sessions) localStorage.removeItem(draftKey(s.id)); state = initial(); restoreRelation(); renderTranscript(); setComposer(); reader.scrollTop = 0; save(); },
    makeFixture: (turnCount = 120, branchCount = 60) => { const fixture = initial(); const root = fixture.sessions[0]; root.turns = Array.from({ length: turnCount }, (_, i) => ({ id: 'fixture-turn-' + i, question: '测试问题 ' + i, answer: [ { id: 'fixture-block-' + i, kind: 'paragraph', text: '同一阅读场景的固定测试内容。'.repeat(8) } ], demo: true })); for (let i = 0; i < branchCount; i++) fixture.sessions.push({ id: 'fixture-branch-' + i, title: '追问 ' + i, parent: 'root', source: { blockId: 'fixture-block-' + (i % turnCount), quote: '同一阅读场景' }, draft: '', turns: [] }); return fixture; },
    seedPerf: turns => { const fixture = initial(); fixture.sessions[0].turns = turns.map((t, i) => ({ id: t.id || 'fixture-turn-' + i, question: t.question, answer: Array.isArray(t.answer) ? t.answer : [{ id: 'fixture-block-' + i, kind: 'paragraph', text: String(t.answer || '') }], demo: true })); window.branchDemo.setState(fixture); }
  };
  if (!session(state.active)) state.active = state.sessions[0].id;
  renderTranscript(); setComposer(); queueReaderPosition(() => { reader.scrollTop = current().viewport || 0; });
  restoreRelation();
})();
