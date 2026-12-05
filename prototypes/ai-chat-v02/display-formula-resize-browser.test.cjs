'use strict';

const assert = require('node:assert/strict');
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
      conversation.turns = [{ id: 'formula-resize', question: '公式编号缩放',
        answer: '前述。\n\n$$' + shortTeX + '$$\n\n后述。\n\n$$' + longTeX + '$$\n\n回到公式 \\eqref{energy}。',
        segments: [] }];
      renderConversation();
    }, fixture);
    const row = page.locator('#formula-resize .equation').first();
    const reference = page.locator('#formula-resize .equation-ref');
    const target = await row.getAttribute('id');
    assert.ok(target);
    for (const width of fixture.widths) {
      await page.setViewportSize({ width, height: 780 });
      const metrics = await row.evaluate(element => {
        const formula = element.querySelector('.math').getBoundingClientRect();
        const label = element.querySelector('.equation-number');
        const number = label.getBoundingClientRect();
        return { label: label.textContent, rightGap: element.getBoundingClientRect().right - number.right,
          midline: (formula.top + formula.bottom - number.top - number.bottom) / 2 };
      });
      assert.equal(metrics.label, '(6)');
      assert.ok(Math.abs(metrics.rightGap) < 1 && Math.abs(metrics.midline) < 1);
      assert.equal(await reference.getAttribute('data-equation-ref'), target);
      assert.equal(await page.locator('#composer').inputValue(), fixture.draft);
    }
    console.log('PASS short display formula, right-aligned number and reference through browser resize');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
