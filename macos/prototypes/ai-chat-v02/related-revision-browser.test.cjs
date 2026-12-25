'use strict';
const {chooseHistoryVersion}=require('./history-picker-test.cjs');

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const primary = '因此约定 $x=1$。\n\n$$x=1\\label{a}\\tag{1}$$';
const dependent = '沿用公式 \\eqref{1:a}。因此约定 $x=1$。';
const instruction = '请改写第 1 轮：把约定改为 x=2，并同步确实沿用了这个定义的结论。';

async function exercise(browser, permission, deny) {
  const page = await browser.newPage({ viewport: { width: 970, height: 790 } });
  page.setDefaultTimeout(5000);
  async function click(locator, button = 'left') {
    await locator.evaluate(element => element.scrollIntoView({ block: 'nearest' }));
    const rect = await locator.boundingBox();
    assert.ok(rect?.width > 0 && rect.height > 0, 'Missing visible click target');
    await page.mouse.click(rect.x + rect.width / 2, rect.y + rect.height / 2, { button });
  }
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  try {
    await page.addInitScript(() => {
      const key = 'texeed-ai-baseline-v02-test';
      if (localStorage.getItem(key)) return;
      const conversation = { id: 'fixture-parent', title: '连带改稿', draft: '', turns: [], entries: [],
        permission: '完全访问', next: 1 };
      localStorage.setItem(key, JSON.stringify({ active: conversation.id, conversations: [conversation],
        sampleHistoryVersion: 1, visualMediaVersion: 1, events: [] }));
    });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1', { waitUntil: 'domcontentloaded' });
    await page.waitForFunction(() => typeof renderConversation === 'function' && !!window.turnRevision);
    const parent = await page.evaluate(({ primary, dependent, permission, deny }) => {
      const c = current();
      c.entries = [];
      c.turns = [
        { id: 'primary', question: '约定', answer: primary, segments: [] },
        { id: 'related', question: '沿用', answer: dependent, segments: [] },
        { id: 'independent', question: '其他', answer: '独立结论保持原样。', segments: [] },
        { id: 'symbols', question: '同符号不同含义', answer: '另一个定义使用 $x=1$，语境彼此独立。', segments: [],
          readingRevisionDraft: { baseVersion: 0, rows: [{ id: 'symbols-p0', level: 0, parts: ['独立用户草稿。'] }] } }
      ];
      if (deny) c.turns.push({ id: 'later', question: '稍后的沿用', answer: dependent, segments: [] });
      c.draft = '保留分支建立前的主稿';
      c.permission = permission;
      renderConversation();
      persist();
      return c.id;
    }, { primary, dependent, permission, deny });
    await click(page.locator('#primary .equation .math'), 'right');
    await click(page.locator('#branch-conversation'));
    await page.locator('#composer').fill('保留子分支首稿');
    const frozen = await page.evaluate(() => {
      const { id, branchSource, inheritedContext, draft } = current();
      return { id, branchSource, inheritedContext, draft };
    });
    await click(page.locator('#branch-origin-return'));
    assert.equal(await page.locator('#composer').inputValue(), '保留分支建立前的主稿');

    await page.locator('#composer').fill(instruction);
    await click(page.locator('#send'));
    const dialog = page.getByRole('dialog', { name: '允许修改会话正文？' });
    const snapshots = () => page.evaluate(id => {
      const turns = state.conversations.find(c => c.id === id).turns;
      return turns.map(turn => ({ source: window.turnRevision.snapshot(turn), author: turn.readingRevisions?.at(-1)?.author,
        count: turn.readingRevisions?.length ?? 0, draft: turn.readingRevisionDraft }));
    }, parent);
    if (permission === '执行前询问') {
      assert.match(await dialog.locator('.revision-approval-question').innerText(), /第 1 轮/);
      assert.deepEqual((await snapshots()).slice(0, 2).map(turn => turn.source), [primary, dependent]);
      await click(dialog.getByRole('button', { name: '同意修改' }));
      assert.match(await dialog.locator('.revision-approval-question').innerText(), /连带修改第 2 轮/);
      const afterPrimary = await snapshots();
      assert.deepEqual(afterPrimary.slice(0, 2).map(turn => turn.count), [1, 0]);
      assert.match(afterPrimary[0].source, /\$x=2\$.*\$\$x=2\\label\{a\}\\tag\{1\}\$\$/s);
      assert.equal(afterPrimary[1].source, dependent);
      await click(dialog.getByText('查看拟保存的正文', { exact: true }));
      assert.equal(await dialog.locator('pre').innerText(), dependent.replace('$x=1$', '$x=2$'));
      await click(dialog.getByRole('button', { name: deny ? '拒绝' : '同意修改' }));
    }
    await dialog.waitFor({ state: 'hidden' });
    const saved = await snapshots();
    assert.equal(saved[0].source, primary.replaceAll('x=1', 'x=2'));
    assert.equal(saved[0].author, 'AI');
    assert.equal(saved[1].source, deny ? dependent : dependent.replace('$x=1$', '$x=2$'));
    assert.equal(saved[1].count, deny ? 0 : 1);
    assert.equal(saved[1].author, deny ? undefined : 'AI');
    assert.equal(saved[2].source, '独立结论保持原样。');
    assert.equal(saved[3].count, 0);
    assert.equal(saved[3].draft.rows[0].parts[0], '独立用户草稿。');
    assert.match(await page.locator('#related .equation-ref').innerText(), /1:1/);
    if (deny) {
      assert.equal(saved[4].source, dependent);
      assert.equal(saved[4].count, 0);
      assert.match(await page.locator('#status').innerText(), /后续写入已停止/);
    } else {
      assert.match(await page.locator('#status').innerText(), /已复核第 4 轮/);
      await click(page.locator('#related .turn-footer'), 'right');
      await click(page.getByRole('menuitem', { name: '编辑历史', exact: true }));
      const history = page.getByRole('dialog', { name: '本轮版本历史' });
      await chooseHistoryVersion(history,'0');
      await click(history.locator('.history-equation-ref'));
      assert.equal(await history.locator('#equation-preview .math').getAttribute('data-tex'), 'x=1\\label{a}\\tag{1}');
      await page.keyboard.press('Escape');
      await click(history.getByRole('button', { name: '关闭' }));
    }
    assert.deepEqual(await page.evaluate(id => {
      const { id: child, branchSource, inheritedContext, draft } = state.conversations.find(c => c.id === id);
      return { id: child, branchSource, inheritedContext, draft };
    }, frozen.id), frozen);
    await click(page.locator('#primary [data-open-child]'));
    assert.match(await page.locator('.branch-origin-view .math').getAttribute('data-tex'), /x=1/);
    await click(page.locator('#branch-origin-return'));
    assert.match(await page.locator('#primary .equation .math').getAttribute('data-tex'), /x=2/);
    await page.reload({ waitUntil: 'domcontentloaded' });
    assert.deepEqual((await snapshots()).slice(0, deny?5:4), saved.slice(0, deny?5:4));
    assert.deepEqual(errors, []);
  } finally {
    await page.close();
  }
}

async function feedbackBeforeApproval(browser) {
  const page = await browser.newPage({ viewport: { width: 970, height: 790 } });
  page.setDefaultTimeout(5000);
  try {
    await page.addInitScript(() => {
      const key = 'texeed-ai-baseline-v02-test';
      if (localStorage.getItem(key)) return;
      const chat = {id: 'fixture-opinion', title: '审批意见', draft: '', turns: [], entries: [], permission: '执行前询问', next: 1};
      localStorage.setItem(key, JSON.stringify({active: chat.id, conversations: [chat], sampleHistoryVersion: 1,
        visualMediaVersion: 1, events: []}));
    });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => {
      const chat = current();
      chat.turns = [{ id: 'opinion-source', question: '原问题', answer: '旧说明留其余内容。', segments: [],
        sentAt: '2026-12-07T00:00:00Z', answeredAt: '2026-12-07T00:00:03Z', incomplete: false }];
      chat.permission = '执行前询问';
      chat.draft = '';
      chat.entries = [];
      renderConversation();
    });
    const approval = page.getByRole('dialog', { name: '允许修改会话正文？' });
    const source = () => page.evaluate(() => window.turnRevision.snapshot(current().turns[0]));
    await page.locator('#composer').fill('请改写第 1 轮：把「旧说明」改为「第一版」');
    await page.locator('#send').click();
    try { await approval.waitFor(); }
    catch (error) {
      error.message += '\n' + JSON.stringify(await page.evaluate(() => ({
        status: document.getElementById('status').textContent,
        dialogs: [...document.querySelectorAll('dialog[open]')].map(node => node.innerText),
        permission: current().permission, turns: current().turns.map(turn => [turn.id, turn.question, turn.answer])
      })));
      throw error;
    }
    assert.equal(await approval.evaluate(node => node.querySelector('.revision-approval-body') === document.activeElement), true);
    await page.keyboard.press('Tab');
    assert.equal(await page.evaluate(() => document.activeElement.tagName), 'SUMMARY');
    await page.keyboard.press('Tab');
    assert.equal(await page.evaluate(() => document.activeElement.textContent), '拒绝');
    await page.keyboard.press('Tab');
    assert.equal(await page.evaluate(() => document.activeElement.textContent), '同意修改');
    assert.equal(await source(), '旧说明留其余内容。');
    await approval.getByRole('button', { name: '其他意见' }).click();
    const editor = approval.getByRole('textbox', { name: '其他意见' });
    assert.equal(await editor.evaluate(el => document.activeElement === el), true);
    await approval.getByRole('button', { name: '提交' }).click();
    assert.equal(await editor.evaluate(el => document.activeElement === el), true);
    await editor.fill('把「旧说明」改为「第二版」');
    await page.keyboard.press('Enter');
    assert.match(await editor.inputValue(), /\n$/);
    await page.keyboard.press('Control+Enter');
    await approval.getByText('查看拟保存的正文').click();
    assert.equal(await approval.locator('pre').innerText(), '第二版留其余内容。');
    assert.equal(await source(), '旧说明留其余内容。');
    await approval.getByRole('button', { name: '同意修改' }).click();
    assert.equal(await source(), '第二版留其余内容。');
    assert.equal(await page.evaluate(() => current().turns[0].readingRevisions.length), 1);
  } finally { await page.close(); }
}

async function cancelApprovalKeepsProjectFocus(browser) {
  const page = await browser.newPage();
  try {
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    const result = await page.evaluate(() => {
      const launcher = document.createElement('button');
      const project = document.createElement('textarea');
      project.value = '保留草稿和选区';
      document.body.append(launcher, project);
      launcher.focus();
      let outcomes = 0;
      const cancel = () => window.turnRevision.showDecision({title: '焦点复测', message: '请选择',
        choices: [['批准', () => outcomes++]], deny: () => outcomes++});
      const dismiss = cancel();
      project.focus();
      project.setSelectionRange(2, 4);
      dismiss();
      const preserved = document.activeElement === project && project.selectionStart === 2 && project.selectionEnd === 4;
      launcher.focus();
      cancel();
      document.querySelector('.revision-approval-window button[aria-label="关闭"]').click();
      return {preserved, returned: document.activeElement === launcher, outcomes};
    });
    assert.deepEqual(result, {preserved: true, returned: true, outcomes: 1});
  } finally { await page.close(); }
}

async function revisionWhileReading(browser, index = path.join(__dirname, 'index.html'), measure = false) {
  const page = await browser.newPage({ viewport: { width: 970, height: 790 } });
  page.setDefaultTimeout(5000);
  const text = '无关答复的第 18 段。';
  const replacement = '更新后的约定。' + '由该约定推得相同的结论。'.repeat(65);
  try {
    await page.addInitScript(() => {
      const chat = {id: 'fixture-viewport', title: '改稿期间阅读', draft: '', turns: [], entries: [], permission: '执行前询问', next: 1};
      localStorage.setItem('texeed-ai-baseline-v02-test', JSON.stringify({active: chat.id, conversations: [chat],
        sampleHistoryVersion: 1, visualMediaVersion: 1, events: []}));
    });
    await page.goto(pathToFileURL(path.resolve(index)).href + '?test=1');
    await page.evaluate(() => {
      const chat = current();
      const completed = {sentAt: '2026-12-07T00:00:00Z', answeredAt: '2026-12-07T00:00:03Z', incomplete: false, segments: []};
      chat.turns = [
        { ...completed, id: 'writeback-source', question: '原问题', answer: '旧说明留其余内容。' },
        { ...completed, id: 'writeback-later', question: '其他问题',
          answer: Array.from({length: 32}, (_, i) => '无关答复的第 ' + (i + 1) + ' 段。').join('\n\n') }
      ];
      chat.permission = '执行前询问';
      chat.draft = '';
      chat.entries = [];
      renderConversation();
    });
    await page.locator('#composer').fill('请改写第 1 轮：把「旧说明」改为「' + replacement + '」');
    await page.locator('#send').click();
    const approval = page.getByRole('dialog', { name: '允许修改会话正文？' });
    try { await approval.waitFor(); }
    catch (error) {
      error.message += '\n' + await page.evaluate(() => $('status').textContent);
      throw error;
    }
    const paragraph = page.getByText(text, { exact: true });
    await paragraph.evaluate(el => el.scrollIntoView({block: 'center'}));
    const ruler = await paragraph.boundingBox();
    const view = await page.locator('#reader').boundingBox();
    await page.mouse.move(view.x + 16, view.y + view.height / 2);
    await page.mouse.wheel(0, 50);
    await page.waitForFunction(y => [...document.querySelectorAll('#writeback-later p')].some(el =>
      el.textContent === '无关答复的第 18 段。' && el.getBoundingClientRect().y < y - 25), ruler.y);
    await paragraph.evaluate(el => {
      el.closest('.answer').focus({preventScroll: true});
      const selection = getSelection(), range = document.createRange();
      range.selectNodeContents(el);
      selection.removeAllRanges();
      selection.addRange(range);
    });
    const cdp = measure ? await page.context().newCDPSession(page) : null;
    if (cdp) {
      await cdp.send('HeapProfiler.collectGarbage');
      await cdp.send('HeapProfiler.startSampling', {samplingInterval: 1024, includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true});
    }
    const sample = await approval.getByRole('button', {name: '同意修改'}).evaluate(async (button, landmark) => {
      const reader = document.querySelector('#reader');
      const find = () => [...document.querySelectorAll('#writeback-later p')].find(el => el.textContent === landmark);
      const relativeY = () => find().getBoundingClientRect().top - reader.getBoundingClientRect().top;
      const before = relativeY(), start = performance.now();
      button.click();
      const actionMs = performance.now() - start;
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      const settledMs = performance.now() - start;
      const viewport = reader.getBoundingClientRect();
      const visibleControls = [...reader.querySelectorAll('input,textarea,select,button,[role=button]')].filter(el => {
        const bounds = el.getBoundingClientRect();
        return bounds.height > 0 && bounds.width > 0 && bounds.bottom > viewport.top && bounds.top < viewport.bottom;
      }).length;
      return {before, after: relativeY(), actionMs, settledMs, visibleControls,
        focus: document.activeElement === find().closest('.answer'), selection: getSelection().toString()};
    }, text);
    const profile = cdp ? (await cdp.send('HeapProfiler.stopSampling')).profile : null;
    if (profile) sample.sampledBytes = profile.samples.reduce((total, item) => total + item.size, 0);
    assert.match(await page.locator('#writeback-source .answer').innerText(), /更新后的约定/);
    return sample;
  } finally { await page.close(); }
}

module.exports = { revisionWhileReading };
if (require.main === module) (async () => {
  const browser = await chromium.launch({ headless: true, args: [
    '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows'
  ] });
  try {
    await exercise(browser, '完全访问', false);
    await exercise(browser, '执行前询问', false);
    await exercise(browser, '执行前询问', true);
    await feedbackBeforeApproval(browser);
    await cancelApprovalKeepsProjectFocus(browser);
    const view = await revisionWhileReading(browser);
    assert.ok(Math.abs(view.before - view.after) < .5, JSON.stringify(view));
    assert.equal(view.focus, true);
    assert.equal(view.selection, '无关答复的第 18 段。');
    console.log('PASS sequential related revision, independent refusals, unchanged drafts and frozen branch context');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
