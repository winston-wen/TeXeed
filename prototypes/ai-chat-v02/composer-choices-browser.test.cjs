'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try {
  ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright'));
} catch {
  console.log('SKIP composer dropdown browser: Playwright unavailable');
  process.exit(0);
}

(async () => {
  const browser = await chromium.launch({
    headless: true, ignoreDefaultArgs: ['--hide-scrollbars'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {})
  });
  try {
    const page = await browser.newPage({ viewport: { width: 700, height: 600 }, deviceScaleFactor: 2 });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
    await page.evaluate(() => {
      const old = current();
      old.turns = []; old.entries = []; old.prototypeAttachments = []; old.draft = '';
      state.reviewTemporaryTurns = []; state.reviewPinnedTurns = [];
      old.permission = '执行前询问'; persist();
    });
    await page.reload();
    const permission = page.locator('#permission'), field = page.locator('#composer');
    const list = page.locator('#composer-choice-list'), options = list.locator('[role=option]');
    const focus = () => page.evaluate(() => document.activeElement.id || document.activeElement.dataset.index);
    const opened = () => list.evaluate(node => node.matches(':popover-open'));
    const selection = () => field.evaluate(node => node.selectionStart);
    const selected = () => list.locator('[aria-selected=true]').textContent();
    const hot = () => list.locator('.choice-hot').textContent();
    const press = key => page.keyboard.press(key);

    const send = page.locator('#send'), status = page.locator('#status');
    assert(await send.isEnabled() && await page.locator('#stop').isHidden());
    await send.click();
    assert.equal(await status.textContent(), '请输入问题，或填写并勾选条目。');
    assert.equal(await page.evaluate(() => current().turns.length), 0);
    await page.evaluate(() => {
      current().prototypeAttachments = [{ id: 'empty-submit-file', name: '样例.txt', size: 1, selected: true }];
      persist();
    });
    await page.reload();
    await send.click();
    assert.equal(await status.textContent(), '请在编辑栏描述要问的问题。');
    assert.equal(await focus(), 'composer');
    await page.evaluate(() => { current().prototypeAttachments = []; persist(); });
    await page.reload();

    await permission.focus();
    await press('Space');
    await press('Enter');
    assert(!await opened());
    await press('F4');
    assert.equal(await selected(), '执行前询问');
    assert.equal(await focus(), '1');
    assert.equal(await hot(), '执行前询问');
    const a = await permission.boundingBox(), b = await list.boundingBox(), r = await options.first().boundingBox();
    assert(Math.abs(a.x - b.x) < 0.05 && Math.abs(a.y - b.y - b.height) < 0.05, JSON.stringify({ a, b }));
    assert(Math.abs(r.height - 27.29) < 0.05 && Math.abs(r.x - b.x - 1) < 0.05);
    assert.equal(await options.first().evaluate(el => getComputedStyle(el).paddingLeft), '8px');
    await press('ArrowDown');
    assert.equal(await hot(), '只读');
    assert.equal(await focus(), '2');
    await press('Tab');
    assert.equal(await focus(), '0');
    assert.equal(await hot(), '只读');
    assert.equal(await permission.inputValue(), '执行前询问');
    await press('Space');
    assert(await opened());
    await press('Enter');
    assert.equal(await focus(), 'permission');
    assert.equal(await permission.inputValue(), '只读');
    await press('Control+ArrowUp');
    assert.equal(await permission.inputValue(), '执行前询问');
    assert.equal(await focus(), 'permission');
    await press('Alt+ArrowUp');
    await press('ArrowUp');
    await press('Escape');
    assert.equal(await permission.inputValue(), '执行前询问');

    await field.fill('这份草稿要保留。ABCDEFGHIJKLMNOPQRSTUVWXYZ');
    const endOfText = { position: { x: 170, y: 20 } };
    await field.evaluate(node => node.setSelectionRange(1, 1));
    await permission.click();
    assert(await opened());
    await field.click(endOfText);
    assert(!await opened());
    assert.equal(await focus(), 'permission');
    assert.equal(await selection(), 1);
    await field.click(endOfText);
    assert.equal(await focus(), 'composer');
    assert.notEqual(await selection(), 1);
    await field.evaluate(node => node.setSelectionRange(1, 1));
    await permission.focus();
    await press('F4');
    await field.click(endOfText);
    assert(!await opened());
    assert.equal(await focus(), 'composer');
    assert.notEqual(await selection(), 1);

    const model = page.locator('#model');
    await model.evaluate(select => {
      for (let i = 0; i < 24; i++) select.add(new Option('目录候选项 '.repeat(i === 23 ? 4 : 1) + i, 'menu-fixture-' + i));
    });
    await model.focus();
    await press('F4');
    assert.equal((await list.boundingBox()).height, 320);
    await press('End');
    assert.equal(await hot(), '目录候选项 '.repeat(4) + '23');
    assert(await list.evaluate(node => node.scrollTop > 0 && node.scrollHeight > node.clientHeight));
    assert.equal(await list.evaluate(node => getComputedStyle(node, '::-webkit-scrollbar').width), '14px');
    await page.setViewportSize({ width: 380, height: 600 });
    await page.waitForFunction(() => {
      const r = document.querySelector('#composer-choice-list').getBoundingClientRect();
      return r.x >= 0 && r.right <= innerWidth + 0.05;
    });
    await press('Escape');
    await page.reload();
    assert.equal(await permission.inputValue(), '执行前询问');
    assert.equal(await field.inputValue(), '这份草稿要保留。ABCDEFGHIJKLMNOPQRSTUVWXYZ');
    assert.deepEqual(errors, []);
    console.log('PASS composer dropdown geometry, split focus/highlight, input dismissal and empty submission');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
