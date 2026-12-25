'use strict';
const { writeFileSync } = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [previous, output, baseline = 'fd37238d'] = process.argv.slice(2);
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
          document.querySelector('.exercise input[type=radio]').focus();
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        });
        await cdp.send('HeapProfiler.collectGarbage');
        await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
          includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
        const cpu = async () => (await cdp.send('Performance.getMetrics')).metrics
          .find(({ name }) => name === 'TaskDuration').value * 1000;
        const before = await cpu();
        const start = await page.evaluate(() => performance.now());
        for (const gesture of ['Space', 'ArrowRight', 'Space', 'Tab', 'Space', 'ArrowRight', 'Space', 'ArrowLeft', 'Space']) {
          await page.keyboard.press(gesture);
        }
        const result = await page.evaluate(async () => {
          const dispatch = performance.now();
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          return { dispatch, settled: performance.now(),
            selected: [...document.querySelectorAll('.exercise :checked')].map(el => el.parentElement.textContent.trim()),
            visibleControls: [...document.querySelectorAll('.exercise input:is([type=radio],[type=checkbox])')].filter(input => {
              const rect = input.getBoundingClientRect();
              const viewport = document.querySelector('#reader').getBoundingClientRect();
              return rect.width && rect.height && rect.top < viewport.bottom && rect.bottom > viewport.top;
            }).length };
        });
        const cpuMS = await cpu() - before;
        const { profile } = await cdp.send('HeapProfiler.stopSampling');
        pair[key] = { dispatchMS: result.dispatch - start, settledMS: result.settled - start, cpuMS,
          sampledBytes: profile.samples.reduce((acc, sample) => acc + sample.size, 0),
          visibleControls: result.visibleControls, selected: result.selected };
      }
      if (i >= 2) pairs.push(pair);
    }
    writeFileSync(output, JSON.stringify({ baseline, chromium: browser.version(),
      scenario: 'Same nine physical key gestures on the prototype exercise; both revisions start with the first radio focused. Two warmups, seven alternating pairs; settle waits two frames. V8 heap sampling interval 4,096 bytes.', pairs }, null, 2) + '\n');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
