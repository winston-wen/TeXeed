'use strict';
const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [previous, output, baseline = 'ea74a8b5'] = process.argv.slice(2);
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
  try {
    const pages = {};
    for (const [key, entry] of Object.entries({ before: previous, candidate: path.join(__dirname, 'index.html') })) {
      const page = await browser.newPage({ viewport: { width: 1000, height: 810 } });
      const cdp = await page.context().newCDPSession(page);
      await page.goto(pathToFileURL(path.resolve(entry)).href + '?test=1');
      await cdp.send('Performance.enable');
      pages[key] = { page, cdp };
    }
    const pairs = [];
    for (let i = 0; i < 9; i++) {
      const pair = {};
      const keys = Object.keys(pages);
      for (const key of i % 2 ? keys.reverse() : keys) {
        const { page, cdp } = pages[key];
        await page.evaluate(async () => {
          const conversation = current();
          conversation.draft = '未发送的折叠夹具';
          conversation.turns = Array.from({ length: 30 }, (_, i) => ({
            id: 'measured-' + i, question: '第 ' + (i + 1) + ' 轮问题', segments: [],
            answer: '普通合成答复', sentAt: '2026-12-07T00:00:00Z', answeredAt: '2026-12-07T00:00:00Z',
            collapsed: i >= 1 && i <= 4
          }));
          renderTurns();
          await document.fonts.ready;
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        });
        const hint = page.locator('#measured-1 .fold-run-hint');
        await hint.scrollIntoViewIfNeeded();
        await cdp.send('HeapProfiler.collectGarbage');
        await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
          includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
        const cpu = async () => (await cdp.send('Performance.getMetrics')).metrics.find(metric => metric.name === 'TaskDuration').value * 1000;
        const before = await cpu();
        const start = await page.evaluate(() => performance.now());
        await hint.dblclick();
        assert.equal(await hint.textContent(), '展开');
        await hint.focus();
        await page.keyboard.press('Enter');
        assert.equal(await hint.textContent(), '收纳');
        const result = await page.evaluate(async () => {
          const dispatched = performance.now();
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          const clip = document.querySelector('#reader').getBoundingClientRect();
          const visibleControls = [...document.querySelectorAll('.fold-number,.fold-run-hint')].filter(el => {
            const box = el.getBoundingClientRect();
            return box.width > 0 && box.top < clip.bottom && box.bottom > clip.top;
          }).length;
          return { dispatched, stable: performance.now(), visibleControls };
        });
        const cpuMS = await cpu() - before;
        const { profile } = await cdp.send('HeapProfiler.stopSampling');
        pair[key] = { dispatchMS: result.dispatched - start, settledMS: result.stable - start, cpuMS,
          sampledBytes: profile.samples.reduce((n, sample) => n + sample.size, 0), visibleControls: result.visibleControls };
      }
      if (i >= 2) pairs.push(pair);
    }
    writeFileSync(output, JSON.stringify({ baseline, chromium: browser.version(),
      scenario: 'Thirty saved rounds; double-click the visible start group hint, focus the new hint, and press Enter to undo grouping. Two warmups and seven alternating pairs. Includes two animation frames after interaction.', pairs }, null, 2) + '\n');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
