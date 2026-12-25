'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

async function replay(browser, folder, historical, measureOnly = false) {
  const page = await browser.newPage({ viewport: { width: 850, height: 690 } });
  const activate = locator => locator.evaluate(element => element.click());
  const waitFor = condition => page.waitForFunction(condition, undefined, { polling: 20, timeout: 5000 });
  try {
    await page.goto(pathToFileURL(path.join(folder, 'branching.html')).href, { timeout: 10000 });
    await page.evaluate(() => branchDemo.reset());
    await activate(page.locator('#demo-forms'));
    const pick = page.locator('.exercise fieldset').last().getByRole('button').first();
    const choices = page.locator('.form-attachment-menu');
    if (historical) await activate(pick);
    else await pick.dispatchEvent('contextmenu', { bubbles: true, cancelable: true, button: 2 });
    await waitFor(() => !document.querySelector('.form-attachment-menu').hidden);
    const menu = await choices.getByRole('button').allTextContents();
    assert.deepEqual(menu, ['上传文件', '引用文件', '引用文件夹']);
    if (!historical) {
      await pick.dispatchEvent('keydown', { bubbles: true, cancelable: true, key: 'Escape' });
      assert.equal(await choices.isVisible(), false);
      await activate(pick);
      await waitFor(() => !document.querySelector('.form-attachment-menu').hidden);
    }
    await activate(choices.getByRole('button', { name: '上传文件' }));
    await page.locator('#form-file-input').setInputFiles({ name: 'notes.txt', mimeType: 'text/plain', buffer: Buffer.from('practice material') });
    await waitFor(() => document.querySelector('#attachments-toggle').textContent.includes('1'));
    const selected = await pick.textContent();
    const selectedHelp = await pick.getAttribute('title');
    await activate(page.locator('#attachments-toggle'));
    const checkbox = page.getByRole('checkbox', { name: '携带附件 notes.txt' });
    const measure = await checkbox.evaluate(async element => {
      const heap = performance.memory.usedJSHeapSize;
      const started = performance.now();
      element.click();
      document.querySelector('.exercise').getBoundingClientRect();
      const dispatch = performance.now() - started;
      await new Promise(resolve => setTimeout(resolve, 45));
      return { dispatch, settled: performance.now() - started, heap: performance.memory.usedJSHeapSize - heap,
        controls: [...document.querySelectorAll('.exercise input, .exercise textarea, .exercise button')]
          .filter(control => control.getClientRects().length).length };
    });
    const unchecked = await pick.getAttribute('title');
    if (!historical) {
      assert.match(selected, /已选择 1 项$/);
      assert.match(selectedHelp, /待发送：notes.txt$/);
      assert.match(unchecked, /未勾选：notes.txt$/);
    }
    if (measureOnly) return { selected, selectedHelp, unchecked, menu, ...measure };
    await activate(checkbox);
    await activate(page.locator('#attachments-close'));
    await activate(page.locator('#send'));
    await waitFor(() => document.querySelector('.exercise fieldset:last-of-type button').getAttribute('aria-disabled') === 'true');
    const locked = await pick.textContent();
    await pick.evaluate(element => {
      element.scrollIntoView({ block: 'center', behavior: 'instant' });
      element.click();
    });
    await activate(page.getByRole('button', { name: '解锁题目', exact: true }));
    await waitFor(() => document.querySelector('.exercise fieldset:last-of-type button').getAttribute('aria-disabled') !== 'true');
    const unlocked = await pick.textContent();
    const unlockedHelp = await pick.getAttribute('title');
    if (!historical) {
      await pick.dispatchEvent('contextmenu', { bubbles: true, cancelable: true, button: 2 });
      await waitFor(() => !document.querySelector('.form-attachment-menu').hidden);
    }
    await page.reload({ timeout: 10000 });
    const reopened = await pick.textContent();
    if (!historical) {
      assert.match(locked, /已提交 1 项$/);
      assert.match(unlocked, /上次提交 1 项$/);
      assert.match(unlockedHelp, /上次提交（不会自动再次上传）：\nnotes.txt$/);
      assert.equal(reopened, unlocked);
    }
    return { selected, selectedHelp, unchecked, locked, unlocked, reopened, menu, ...measure };
  } finally { await page.close(); }
}

(async () => {
  const candidate = path.resolve(process.argv[2]);
  const before = process.argv[3] && path.resolve(process.argv[3]);
  const repeats = Number(process.argv[4] || 7);
  const browser = await chromium.launch({ headless: true, args: ['--enable-precise-memory-info', '--disable-background-timer-throttling',
    '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    if (!before) { console.log(JSON.stringify(await replay(browser, candidate, false), null, 2)); return; }
    const pairs = [];
    for (let index = 0; index <= repeats; index++) {
      const pair = {};
      const variants = [['before', before], ['candidate', candidate]];
      for (const [key, folder] of index % 2 ? variants.reverse() : variants) pair[key] = await replay(browser, folder, key === 'before', true);
      if (index) pairs.push(pair);
    }
    console.log(JSON.stringify({ browser: browser.version(), viewport: [850, 690], pairs }, null, 2));
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
