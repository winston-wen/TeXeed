const assert = require('node:assert/strict');
const { pathToFileURL } = require('node:url');
const path = require('node:path');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH);

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    async function sample(directory) {
      const page = await browser.newPage({ viewport: { width: 1020, height: 900 }, deviceScaleFactor: 3 });
      try {
        const session = await page.context().newCDPSession(page);
        await page.goto(pathToFileURL(path.join(directory, 'index.html')).href + '?test=1');
        await page.evaluate(async () => {
          await document.fonts.ready;
          current().turns = [
            { id: 'axis', question: '行内公式与文字基线', answer: '# 恢复答案 $x=2$ 恢复答案\n\n恢复答案 $x^2$ 恢复答案', sections: {} },
            { id: 'follow-up', question: '同会话追问', answer: '答复', sections: {}, request: { annotations: [
              { block: 'axis-p0', endTextOffset: '恢复答案  恢复答案'.length },
              { block: 'axis-p1', endTextOffset: '恢复答案  恢复答案'.length }
            ] } }
          ];
          window.renderProbe = () => {
            renderTurns();
            window.alignReadingMedia(document.querySelector('#thread'));
            document.querySelector('#thread').getBoundingClientRect();
          };
          window.renderProbe();
        });
        await session.send('HeapProfiler.collectGarbage');
        const before = (await session.send('Runtime.getHeapUsage')).usedSize;
        const result = await page.evaluate(async () => {
          const start = performance.now();
          for (let i = 0; i < 12; i++) window.renderProbe();
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          const reader = document.querySelector('#reader');
          const bounds = reader.getBoundingClientRect();
          const visibleControls = [...reader.querySelectorAll('button, a, input, select, textarea')].filter(element => {
            const rect = element.getBoundingClientRect();
            return rect.left < bounds.right && rect.right > bounds.left && rect.top < bounds.bottom && rect.bottom > bounds.top;
          }).length;
          const bubbles = [...reader.querySelectorAll('.reading-bubble')];
          return { renderAndSettleMilliseconds: +(performance.now() - start).toFixed(3), visibleControls, bubbles: bubbles.length,
            glyph: bubbles[0]?.textContent, face: getComputedStyle(bubbles[0]).fontFamily, nodes: reader.querySelectorAll('*').length };
        });
        await session.send('HeapProfiler.collectGarbage');
        result.netRetainedJSBytes = (await session.send('Runtime.getHeapUsage')).usedSize - before;
        assert.equal(result.bubbles, 2);
        return result;
      } finally {
        await page.close();
      }
    }
    const [before, after] = process.argv.slice(2);
    const samples = [];
    for (let pair = 0; pair < 8; pair++) {
      const variants = pair % 2 ? [['before', before], ['after', after]] : [['after', after], ['before', before]];
      const results = {};
      for (const [name, directory] of variants) results[name] = await sample(directory);
      if (pair) samples.push(results);
    }
    const median = (variant, key) => samples.map(sample => sample[variant][key]).sort((a, b) => a - b)[3];
    const medians = {};
    for (const variant of ['before', 'after']) {
      medians[variant] = Object.fromEntries(['renderAndSettleMilliseconds','netRetainedJSBytes','visibleControls','nodes'].map(key => [key, median(variant, key)]));
    }
    console.log(JSON.stringify({ baseline: '44b12f8', chromium: browser.version(), window: [1020,900,3],
      method: 'Mac headless Chromium. Identical two-link fixture. Alternating fresh pages, one warm-up and seven paired samples. Twelve renderTurns, alignReadingMedia and layout flushes, followed by two animation frames. JS heap deltas after explicit garbage collection.',
      medians, samples }, null, 2));
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
