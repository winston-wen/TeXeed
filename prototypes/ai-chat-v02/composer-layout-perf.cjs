'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const [reference, output, samples = '7'] = process.argv.slice(2);
const fixtures = { before: reference, after: path.join(__dirname, 'index.html') };
const median = numbers => numbers.sort((a, b) => a - b)[Math.floor(numbers.length / 2)];

(async () => {
  const browser = await chromium.launch({
    headless: true, args: ['--enable-precise-memory-info'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {})
  });
  const measure = async file => {
    const page = await browser.newPage({ viewport: { width: 850, height: 800 }, deviceScaleFactor: 2 });
    const phases = {};
    const snapshot = () => page.evaluate(async () => {
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      const panel = document.querySelector('.composer-shell');
      const contents = panel.querySelector('#composer');
      return { controls: [...panel.querySelectorAll('textarea,button,select')].filter(e =>
        e.getClientRects().length).length, heap: performance.memory?.usedJSHeapSize ?? null,
        draft: contents.value, editorHeight: contents.closest('.code-editor').clientHeight,
        footerHeight: panel.querySelector('.composer-toolbar').getBoundingClientRect().height };
    });
    try {
      for (const [name, width] of [['open', 850], ['widen', 1200], ['narrow', 420]]) {
        const t0 = performance.now();
        if (name === 'open') {
          await page.goto(pathToFileURL(file).href + '?preview=visual&test=1');
          await page.evaluate(() => document.fonts.ready);
        } else {
          await page.setViewportSize({ width, height: 800 });
        }
        phases[name] = { ...await snapshot(), elapsedMs: performance.now() - t0 };
        if (name === 'open') await page.locator('#composer').fill('第一行 123\n第二行 456\n第三行 789');
      }
      if (phases.widen.draft !== phases.narrow.draft || !phases.narrow.draft)
        throw new Error('Resizing did not preserve the draft.');
      return phases;
    } finally { await page.close(); }
  };
  try {
    const pairs = [], stats = {};
    for (let i = 0; i <= Number(samples); i++) {
      const pair = {};
      for (const side of i % 2 ? ['after', 'before'] : ['before', 'after'])
        pair[side] = await measure(fixtures[side]);
      if (i > 0) pairs.push(pair);
    }
    for (const phase of ['open', 'widen', 'narrow']) {
      stats[phase] = {};
      for (const metric of ['elapsedMs', 'heap', 'controls']) {
        stats[phase][metric] = {
          before: median(pairs.map(p => p.before[phase][metric])),
          after: median(pairs.map(p => p.after[phase][metric])),
          pairedDelta: median(pairs.map(p => p.after[phase][metric] - p.before[phase][metric]))
        };
      }
    }
    // The draft is a fixed fixture, not application or user data.
    fs.writeFileSync(output, JSON.stringify({ browser: browser.version(), viewports: [850, 1200, 420],
      warmupPairs: 1, settleAnimationFrames: 2, stats, pairs }, null, 2) + '\n');
    console.log(stats);
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
