'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/performance-fixtures/ai-display-formula-layout.json');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: fixture.widths[0], height: 780 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(({ shortTeX, longTeX, draft }) => {
      const conversation = current();
      conversation.draft = draft;
      const following = Array.from({length: 24}, (_, i) => `下面读段 ${i + 1}。`).join('\n\n');
      conversation.turns = [{ id: 'formula-resize', question: '公式编号缩放',
        answer: '前述。\n\n$$' + shortTeX + '$$\n\n后述。\n\n$$' + longTeX + '$$\n\n回到公式 \\eqref{energy}。\n\n' + following,
        segments: [] }];
      renderConversation();
      const cancel = cancelReadingRestore;
      window.formulaRestoreCancels = 0;
      cancelReadingRestore = (...args) => { window.formulaRestoreCancels++; return cancel(...args); };
    }, fixture);
    const row = page.locator('#formula-resize .equation').first();
    const wide = page.locator('#formula-resize .equation').last();
    const wideMath = wide.locator(':scope > .math');
    const reference = page.locator('#formula-resize .equation-ref');
    const target = await row.getAttribute('id');
    assert.ok(target);
    const readings = [];
    for (const width of fixture.widths) {
      await page.setViewportSize({ width, height: 780 });
      const metrics = await row.evaluate(element => {
        const formula = element.querySelector('.math').getBoundingClientRect();
        const label = element.querySelector('.equation-number');
        const number = label.getBoundingClientRect();
        const pane = element.closest('.chat').getBoundingClientRect();
        return { label: label.textContent, rightGap: element.getBoundingClientRect().right - number.right,
          formulaLeft: formula.left - pane.left, labelRight: number.right - pane.left,
          midline: (formula.top + formula.bottom - number.top - number.bottom) / 2 };
      });
      assert.equal(metrics.label, '(6)');
      assert.ok(Math.abs(metrics.rightGap - 22) < 1 && Math.abs(metrics.midline) < 1);
      assert.ok(Math.abs(metrics.formulaLeft - 128) < 1 && Math.abs(metrics.labelRight - width + 79) < 1, JSON.stringify(metrics));
      assert.equal(await reference.getAttribute('data-equation-ref'), target);
      assert.equal(await page.locator('#composer').inputValue(), fixture.draft);
      assert.equal(await row.locator('.math').evaluate(el => el.scrollWidth - el.clientWidth), 0);
      await wide.scrollIntoViewIfNeeded();
      const measure = () => wide.evaluate(el => {
        const math = el.querySelector(':scope > .math');
        const label = el.querySelector('.equation-number').getBoundingClientRect();
        return { horizontal: math.scrollLeft, range: math.scrollWidth - math.clientWidth,
          rowRange: el.scrollWidth - el.clientWidth, label: [label.x, label.y],
          outerY: document.getElementById('reader').scrollTop, width: Math.ceil(math.getBoundingClientRect().width) };
      });
      const before = await measure();
      assert.ok(before.range > 1000 && before.rowRange <= 1);
      await wideMath.hover();
      const cancels = () => page.evaluate(() => window.formulaRestoreCancels);
      const beforeCancel = await cancels();
      await page.mouse.wheel(150, 0);
      await page.waitForFunction(({ target, start }) => document.getElementById(target).querySelector('.math').scrollLeft > start,
        { target: await wide.getAttribute('id'), start: before.horizontal });
      const after = await measure();
      assert.ok(after.horizontal > before.horizontal);
      assert.deepEqual(after.label, before.label);
      assert.equal(after.outerY, before.outerY);
      assert.equal(await cancels(), beforeCancel);
      // Chromium keeps the current scroll target latched until the wheel gesture ends.
      await page.waitForTimeout(180);
      await page.mouse.wheel(0, 42);
      try {
        await page.waitForFunction(y => document.getElementById('reader').scrollTop > y, after.outerY, { timeout: 2000 });
      } catch (error) {
        console.error(await wideMath.evaluate(math => {
          const reader = document.getElementById('reader');
          return { reader: [reader.scrollTop, reader.scrollHeight, reader.clientHeight],
            inner: [math.scrollTop, math.scrollHeight, math.clientHeight, getComputedStyle(math).overflowY],
            cancel: window.formulaRestoreCancels };
        }));
        throw error;
      }
      assert.ok(await cancels() > beforeCancel);
      readings.push({ width, short: metrics, before, after, afterVertical: await measure() });
    }
    await wideMath.click({ button: 'right' });
    await page.locator('#annotate').click();
    await page.locator('#annotation-input').fill('长行间公式批注');
    await page.locator('#send-annotation').click();
    const selected = text => text.replace(/^\$\$\s*|\$\$\s*$/g, '');
    assert.equal(selected(await page.evaluate(() => current().entries.at(-1).quote)), fixture.longTeX);
    await wide.locator('.equation-number').click({ button: 'right' });
    await page.locator('#branch-conversation').click();
    assert.equal(selected(await page.evaluate(() => current().branchSource.quote)), fixture.longTeX);
    const expected = await page.evaluate(() => current().branchSource.parentId);
    await page.locator('#branch-origin-return').click();
    assert.equal(await page.evaluate(() => current().id), expected);
    assert.equal(await page.locator('#composer').inputValue(), fixture.draft);
    assert.equal(await page.locator('#formula-resize .passage [data-open-child]').count(), 1);
    if (process.env.TEXEED_WIDE_FORMULA_EVIDENCE) {
      fs.writeFileSync(process.env.TEXEED_WIDE_FORMULA_EVIDENCE, JSON.stringify({ readings, branchReturn: true }, null, 2) + '\n');
    }
    console.log('PASS short and long display formulas, independent horizontal scrolling, whole-formula annotation and branch return');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
