'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const source = fs.readFileSync(path.join(__dirname, 'app.js'), 'utf8');
const start = source.indexOf("$('reader').addEventListener('wheel',event=>{");
const end = source.indexOf("$('reader').addEventListener('pointerdown'", start);
assert.ok(start >= 0 && end > start);
const handler = source.slice(start, end);
assert.ok(fs.readFileSync(path.join(__dirname, 'index.html'), 'utf8').includes(handler));

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 620, height: 500 } });
    await page.setContent(`
      <style>
        #reader { width: 510px; height: 240px; overflow: auto }
        .buffer { height: 270px }
        .table-wrap { max-width: 100%; overflow-x: auto; overscroll-behavior-inline: contain }
        table { width: 1260px }
      </style>
      <main id="reader">
        <div class="buffer"></div>
        <div class="table-wrap"><table><tr><td>LEFT-EDGE-0620</td><td>RIGHT-EDGE-0620</td></tr></table></div>
        <div class="buffer"></div>
      </main>`);
    const results = await page.evaluate(listener => {
      const $ = id => document.getElementById(id);
      let cancels = 0;
      const cancelReadingRestore = () => cancels++;
      eval(listener);
      const table = document.querySelector('.table-wrap');
      const gestures = [
        { deltaX: 110, deltaY: 5 },
        { deltaX: 25, deltaY: 25 },
        { deltaY: 40, shiftKey: true },
        { deltaX: 5, deltaY: 45 },
      ];
      const marks = gestures.map(options => {
        table.dispatchEvent(new WheelEvent('wheel', { bubbles: true, ...options }));
        return cancels;
      });
      return { marks, range: table.scrollWidth - table.clientWidth };
    }, handler);
    assert.deepEqual(results.marks, [0, 0, 0, 1]);
    assert.ok(results.range > 150);
    console.log('PASS generated prototype keeps the reading anchor for table-only scroll gestures');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
