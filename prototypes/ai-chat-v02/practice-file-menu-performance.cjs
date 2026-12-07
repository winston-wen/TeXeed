'use strict';
const { writeFileSync } = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [previous, output, baseline = '88e370c0'] = process.argv.slice(2);
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
  try {
    const variants = { before: previous, candidate: path.join(__dirname, 'branching.html') };
    const pages = {};
    for (const [key, file] of Object.entries(variants)) {
      const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
      const cdp = await page.context().newCDPSession(page);
      await page.goto(pathToFileURL(path.resolve(file)).href);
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
          branchDemo.reset();
          document.querySelector('#demo-forms').click();
          await document.fonts.ready;
          document.querySelector('.exercise [data-form-field]').focus();
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        });
        await cdp.send('HeapProfiler.collectGarbage');
        await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
          includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
        const cpu = async () => (await cdp.send('Performance.getMetrics')).metrics
          .find(({ name }) => name === 'TaskDuration').value * 1000;
        const before = await cpu();
        const button = page.locator('.exercise [data-form-field]');
        await button.scrollIntoViewIfNeeded();
        const box = await button.boundingBox();
        const start = await page.evaluate(() => performance.now());
        await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
        const opened = await page.evaluate(async () => {
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          const menu = document.querySelector('.form-attachment-menu');
          return { timestamp: performance.now(), visibleRows: [...menu.children].filter(row => row.getClientRects().length).length };
        });
        await page.keyboard.press('Escape');
        const result = await page.evaluate(async () => {
          const dispatch = performance.now();
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          return { dispatch, settled: performance.now(),
            remainedOpen: !document.querySelector('.form-attachment-menu').hidden,
            sourceFocused: document.activeElement === document.querySelector('.exercise [data-form-field]') };
        });
        const cpuMS = await cpu() - before;
        const { profile } = await cdp.send('HeapProfiler.stopSampling');
        if (opened.visibleRows !== 3 || result.remainedOpen || !result.sourceFocused) throw Error('Missing menu or focus restoration');
        pair[key] = { openedMS: opened.timestamp - start, dispatchMS: result.dispatch - start, settledMS: result.settled - start, cpuMS,
          sampledBytes: profile.samples.reduce((acc, sample) => acc + sample.size, 0), visibleControls: opened.visibleRows };
      }
      if (i >= 2) pairs.push(pair);
    }
    writeFileSync(output, JSON.stringify({ baseline, chromium: browser.version(),
      scenario: 'Click the same exercise attachment button at its center, wait two frames, press Escape, and wait two more frames. Two warmups, seven alternating pairs. V8 heap sampling interval 4,096 bytes.', pairs }, null, 2) + '\n');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
