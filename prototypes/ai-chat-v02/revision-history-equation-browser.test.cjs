'use strict';
const {picker,chooseHistoryVersion}=require('./history-picker-test.cjs');

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/performance-fixtures/ai-history-equation/equations.json');

(async () => {
  const browser = await chromium.launch({ headless: true,
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href);
    await page.evaluate(({ multi }) => {
      const conversation = current();
      conversation.draft = '这个草稿不受历史窗口影响';
      conversation.turns = [
        { id: 'leading', question: '第一轮', answer: '隔开。', segments: [] },
        { id: 'target', question: '定义', answer: '$$' + multi + '\\tag{3}$$', segments: [] },
        { id: 'origin', question: '引用', answer: '由公式\\eqref{2:3}说明。缺失\\eqref{66:1}。', segments: [] }
      ];
      renderConversation();
      persist();
    }, fixture);
    const footer = page.locator('#origin .turn-footer');
    await footer.click({ button: 'right' });
    await page.getByRole('menuitem', { name: '整理这一轮', exact: true }).click();
    const draft = page.locator('#origin .words[contenteditable=true]');
    await draft.evaluate(node => {
      node.focus();
      const range = document.createRange();
      range.selectNodeContents(node);
      range.collapse(false);
      getSelection().removeAllRanges();
      getSelection().addRange(range);
    });
    await page.keyboard.insertText('已校对。');
    await page.keyboard.press('Control+s');
    await page.waitForFunction(() => current().turns.at(-1).originalEquationPreviews?.['2:3']);
    await page.evaluate(() => {
      const conversation = current();
      conversation.turns.shift();
      const target = conversation.turns[0];
      target.answer = '$$x=42\\tag{7}$$';
      delete target.answerHtml;
      renderConversation();
      persist();
    });
    await page.reload();
    await footer.click({ button: 'right' });
    await page.getByRole('menuitem', { name: '编辑历史', exact: true }).click();
    const history = page.getByRole('dialog', { name: '本轮版本历史' });
    const chooser = picker(history);
    assert.equal(await chooser.getAttribute('data-version'), '1');
    await chooseHistoryVersion(history,'0');
    const link = history.getByRole('button', { name: '(2:3)', exact: true });
    const anchor = await link.boundingBox();
    await link.click();
    const preview = history.getByLabel('公式预览');
    await preview.waitFor();
    assert.equal(await preview.locator('.math').getAttribute('data-tex'), fixture.multi + '\\tag{3}');
    assert.equal(await preview.locator('.equation-number').textContent(), '(2:3)');
    const historicalNumber = await preview.locator('.equation-number').evaluate(element => {
      const font = getComputedStyle(element);
      return { family: font.fontFamily, size: font.fontSize };
    });
    assert.match(historicalNumber.family, /Times New Roman/);
    assert.equal(historicalNumber.size, '13px');
    assert.equal((await link.boundingBox()).y, anchor.y);
    await link.dblclick();
    assert.equal(await preview.locator('.equation-number').textContent(), '(2:3)');
    await page.keyboard.press('Escape');
    await preview.waitFor({ state: 'detached' });
    assert.ok(await history.isVisible());
    await history.getByRole('button', { name: '(66:1 ?)', exact: true }).click();
    assert.equal(await preview.textContent(), '未找到引用的公式');
    await chooseHistoryVersion(history,'1');
    assert.equal(await preview.count(), 0);
    await history.getByRole('button', { name: '关闭' }).click();
    assert.equal(await page.locator('#composer').inputValue(), '这个草稿不受历史窗口影响');
    console.log('PASS frozen historical cross-turn preview, caption, missing reference, switch and draft.');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
