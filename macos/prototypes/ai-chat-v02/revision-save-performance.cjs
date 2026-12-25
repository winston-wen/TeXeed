'use strict';

const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [before, after, output] = process.argv.slice(2);
  const viewport = { width: 876, height: 795 };
  const browser = await chromium.launch({ headless: true });
  async function measure(entry) {
    const page = await browser.newPage({ viewport });
    try {
      const cdp = await page.context().newCDPSession(page);
      await cdp.send('Performance.enable');
      await page.goto(pathToFileURL(resolve(entry)).href + '?test=1');
      await page.evaluate(async () => {
        await document.fonts.ready;
        current().draft = '独立的现有草稿';
        current().turns = [
          { id: 'revision', question: '请说明', answer: '这一段可整理。', segments: [] },
          { id: 'ordinary', question: '另一个问题', answer: '这是另一个答复。', segments: [] },
        ];
        renderConversation();
      });
      const prose = page.locator('#revision .passage-body').first();
      await prose.scrollIntoViewIfNeeded();
      await page.waitForFunction(() => !restoring);
      await prose.click({ button: 'right' });
      await page.getByRole('menuitem', { name: '整理这一段', exact: true }).click();
      await page.keyboard.press('End');
      await page.keyboard.insertText(' 已校对。');
      await page.keyboard.press('Escape');
      await cdp.send('HeapProfiler.collectGarbage');
      await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
        includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
      const cpu = async () => 1000 * (await cdp.send('Performance.getMetrics')).metrics.find(metric => metric.name === 'TaskDuration').value;
      const cpuBefore = await cpu(), started = performance.now();
      await page.keyboard.press('Control+s');
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      const settledMs = performance.now() - started, cpuMs = await cpu() - cpuBefore;
      const { profile } = await cdp.send('HeapProfiler.stopSampling');
      const sample = await page.evaluate(() => {
        const viewport = document.querySelector('.app').getBoundingClientRect();
        const controls = [...document.querySelectorAll('.app :is(button,input,textarea,select,[tabindex])')]
          .filter(node => {
            const box = node.getBoundingClientRect();
            return box.width && box.height && box.top < viewport.bottom && box.bottom > viewport.top;
          }).length;
        return { controls, focus: document.activeElement.tagName, history: current().turns[0].readingRevisions?.length,
          draft: current().draft, ordinary: current().turns[1].answer };
      });
      assert.equal(sample.history, 1);
      assert.equal(sample.draft, '独立的现有草稿');
      assert.equal(sample.ordinary, '这是另一个答复。');
      return { settledMs, cpuMs, controls: sample.controls, focus: sample.focus,
        sampledBytes: profile.samples.reduce((total, item) => total + item.size, 0) };
    } finally { await page.close(); }
  }
  try {
    const pairs = [], fixtures = { before, after };
    for (let i = 0; i < 8; i++) {
      const pair = {};
      for (const side of i % 2 ? ['after', 'before'] : ['before', 'after']) pair[side] = await measure(fixtures[side]);
      assert.equal(pair.after.focus, 'MAIN');
      if (i) pairs.push(pair);
    }
    writeFileSync(output, JSON.stringify({ chromium: browser.version(), viewport, warmupPairs: 1, pairs }, null, 2) + '\n');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
