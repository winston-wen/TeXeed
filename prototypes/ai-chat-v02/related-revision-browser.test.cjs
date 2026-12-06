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
    const dialog = page.getByRole('dialog', { name: 'AI 改稿 · 原型模拟' });
    const snapshots = () => page.evaluate(id => {
      const turns = state.conversations.find(c => c.id === id).turns;
      return turns.map(turn => ({ source: window.turnRevision.snapshot(turn), author: turn.readingRevisions?.at(-1)?.author,
        count: turn.readingRevisions?.length ?? 0, draft: turn.readingRevisionDraft }));
    }, parent);
    if (permission === '执行前询问') {
      assert.match(await dialog.locator('.revision-feedback').innerText(), /第 1 轮/);
      assert.deepEqual((await snapshots()).slice(0, 2).map(turn => turn.source), [primary, dependent]);
      await click(dialog.getByRole('button', { name: '同意修改' }));
      assert.match(await dialog.locator('.revision-feedback').innerText(), /连带修改第 2 轮/);
      const afterPrimary = await snapshots();
      assert.deepEqual(afterPrimary.slice(0, 2).map(turn => turn.count), [1, 0]);
      assert.match(afterPrimary[0].source, /\$x=2\$.*\$\$x=2\\label\{a\}\\tag\{1\}\$\$/s);
      assert.equal(afterPrimary[1].source, dependent);
      await click(dialog.getByText('查看拟保存正文', { exact: true }));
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

(async () => {
  const browser = await chromium.launch({ headless: true, args: [
    '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows'
  ] });
  try {
    await exercise(browser, '完全访问', false);
    await exercise(browser, '执行前询问', false);
    await exercise(browser, '执行前询问', true);
    console.log('PASS sequential related revision, independent refusals, unchanged drafts and frozen branch context');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
