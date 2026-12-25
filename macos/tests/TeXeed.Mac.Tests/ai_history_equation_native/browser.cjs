'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../performance-fixtures/ai-history-equation/equations.json');

const before = process.argv[2];
const after = process.argv[3];
const count = Number(process.argv[4] || 7);
const beforeHasPreview = process.argv.includes("--before-has-preview");
assert.ok(before && after && Number.isInteger(count) && count > 0);

function median(values) {
  const ordered = values.toSorted((left, right) => left - right);
  const midpoint = Math.floor(ordered.length / 2);
  return ordered.length % 2 ? ordered[midpoint] : (ordered[midpoint - 1] + ordered[midpoint]) / 2;
}

async function sample(browser, folder) {
  const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
  try {
    await page.goto(pathToFileURL(path.resolve(folder, 'index.html')).href);
    await page.evaluate(({ multi, historicalCaption }) => {
      const turn = { id: 'origin', question: '引用', answer: '由公式\\eqref{2:3}说明。', segments: [],
        originalEquationPreviews: { '2:3': { tex: multi, caption: historicalCaption } },
        readingRevisions: [{ id: 'revision', author: 'AI', at: '2026-12-06T00:00:00Z', rows: [
          { id: 'origin-p0', level: 0, parts: ['由公式\\eqref{2:3}说明。已校对。'] }
        ], equationPreviews: { '2:3': { tex: multi, caption: historicalCaption } } }] };
      current().turns = [turn];
      renderConversation();
    }, fixture);
    await page.locator('#origin .turn-footer').click({ button: 'right' });
    return await page.evaluate(async () => {
      const heap = () => performance.memory?.usedJSHeapSize ?? 0;
      const previous = heap();
      const start = performance.now();
      document.getElementById('reply-footer-history').click();
      const history = document.querySelector('dialog[aria-label="本轮版本历史"]');
      const chooser = history.querySelector('select');
      const preview = history.querySelector('article');
      if (chooser) {
        chooser.value = '0';
        chooser.dispatchEvent(new Event('change'));
      } else {
        history.querySelector('[role=combobox]').dispatchEvent(new KeyboardEvent('keydown', {key:'ArrowDown',bubbles:true}));
      }
      preview.getBoundingClientRect();
      const openedAndSelected = performance.now() - start;
      const clicked = performance.now();
      (preview.querySelector('.history-equation-ref') ?? preview.querySelector('p')).click();
      const popup = history.querySelector('#equation-preview');
      popup?.getBoundingClientRect();
      const dispatch = performance.now() - clicked;
      await new Promise(ready => requestAnimationFrame(() => requestAnimationFrame(ready)));
      await new Promise(ready => setTimeout(ready, 60));
      const settled = performance.now() - start;
      const controls = [...history.querySelectorAll('button,input,select')].filter(node => node.getClientRects().length).length;
      return { openedAndSelected, dispatch, settled, heapDelta: heap() - previous, controls,
        previewCaption: popup?.querySelector('.equation-number')?.textContent ?? '',
        previewTex: popup?.querySelector('.math')?.dataset.tex ?? '' };
    });
  } finally { await page.close(); }
}

(async () => {
  const browser = await chromium.launch({ headless: true, args: ['--enable-precise-memory-info'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const pairs = [];
    for (let index = 0; index <= count; index++) {
      const versions = [['before', before], ['candidate', after]];
      if (index % 2) versions.reverse();
      const row = {};
      for (const [name, folder] of versions) row[name] = await sample(browser, folder);
      assert.equal(row.before.previewCaption, beforeHasPreview ? '(' + fixture.historicalCaption + ')' : '');
      assert.equal(row.candidate.previewCaption, '(' + fixture.historicalCaption + ')');
      assert.equal(row.candidate.previewTex, fixture.multi);
      if (index) pairs.push(row);
    }
    const keys = ['openedAndSelected', 'dispatch', 'settled', 'heapDelta', 'controls'];
    const pairedMedianDelta = Object.fromEntries(keys.map(key => [key, median(pairs.map(row => row.candidate[key] - row.before[key]))]));
    console.log(JSON.stringify({ chromium: browser.version(), viewport: [1000, 800], pairs, pairedMedianDelta }, null, 2));
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
