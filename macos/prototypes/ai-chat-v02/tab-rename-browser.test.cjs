'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {})
  });
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    const original = 'Original synthetic title';
    const renamed = 'Renamed synthetic title';
    await page.evaluate(title => {
      state.conversations = [
        { id: 'left', title, draft: 'Preserved draft left + local', turns: [], entries: [], next: 1 },
        { id: 'target', title, draft: 'Preserved draft', turns: [], entries: [], next: 1 }
      ];
      state.active = 'left';
      openTabs = ['left', 'target'];
      openConversation('left');
    }, original);
    const tab = id => page.locator(`[data-tab="${id}"]`);
    const dialog = page.locator('#rename-dialog');
    const input = dialog.locator('#rename-title');
    const save = dialog.locator('#rename-save');
    async function expectSelection() {
      await dialog.waitFor();
      assert.equal(await input.inputValue(), original);
      assert.deepEqual(await input.evaluate(field => [field === document.activeElement, field.selectionStart, field.selectionEnd]),
        [true, 0, original.length]);
    }

    await tab('target').dblclick({ position: { x: 2, y: 17 } });
    await expectSelection();
    assert.equal(await tab('left').getAttribute('aria-selected'), 'true');
    await input.fill('Cancelled title');
    await page.keyboard.press('Escape');
    await dialog.waitFor({ state: 'hidden' });
    assert.equal(await tab('target').getAttribute('title'), original);

    await tab('target').locator('.tab-label').dblclick();
    await expectSelection();
    assert.equal(await tab('target').getAttribute('aria-selected'), 'true');
    await input.fill('  ');
    assert.equal(await save.isDisabled(), true);
    await page.keyboard.press('Enter');
    assert.equal(await dialog.isVisible(), true);
    await input.fill('x'.repeat(200));
    await page.keyboard.press('End');
    await page.keyboard.type('z');
    assert.equal((await input.inputValue()).length, 200);
    await input.fill('  ' + renamed + '  ');
    await page.keyboard.press('Enter');
    await dialog.waitFor({ state: 'hidden' });
    await page.reload();
    assert.equal(await tab('left').getAttribute('title'), original);
    assert.equal(await tab('target').getAttribute('title'), renamed);
    assert.deepEqual(await page.evaluate(() =>
      JSON.parse(localStorage.getItem(KEY)).conversations.map(entry => [entry.id, entry.draft])),
    [['left', 'Preserved draft left + local'], ['target', 'Preserved draft']]);

    const boundary = '甲'.repeat(29) + '👨‍👩‍👧‍👦';
    const longer = '乙'.repeat(28) + '👩🏽‍💻' + '丙丁';
    await page.setViewportSize({ width: 480, height: 800 });
    await page.evaluate(({ boundary, longer }) => {
      state.conversations[0].title = boundary;
      state.conversations[1].title = longer;
      renderTabs();
    }, { boundary, longer });
    assert.equal(await tab('left').locator('.tab-label').textContent(), boundary);
    assert.equal(await tab('target').locator('.tab-label').textContent(), '乙'.repeat(28) + '👩🏽‍💻…');
    assert.equal(await tab('target').getAttribute('title'), longer);
    const titleFitsLabel = await tab('left').locator('.tab-label').evaluate(label => {
      const text = document.createRange();
      text.selectNodeContents(label);
      return text.getBoundingClientRect().width <= label.getBoundingClientRect().width + 1;
    });
    assert.equal(titleFitsLabel, true);
    const strip = page.locator('#workspace-tabs');
    await strip.evaluate(node => { node.scrollLeft = node.scrollWidth; });
    assert.ok(await strip.evaluate(node => node.scrollLeft) > 0);
    await tab('target').locator('.tab-label').click();
    assert.equal(await tab('target').getAttribute('aria-selected'), 'true');
    assert.equal(await page.locator('#composer').inputValue(), 'Preserved draft');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
