'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const [reference, output] = process.argv.slice(2);
if (!reference || !output) throw new Error('Usage: node browser.cjs <extracted reference root> <output.json>');
const prototype = 'prototypes/ai-chat-v02/branching.html';
const root = path.resolve(__dirname, '../../..');
const variantPaths = { before: path.resolve(reference, prototype), candidate: path.join(root, prototype) };
(async () => {
  const browser = await chromium.launch({headless: true, args: ['--enable-precise-memory-info']});
  try {
    const pages = {};
    for (const [variant, file] of Object.entries(variantPaths)) {
      const page = await browser.newPage({ viewport: { width: 850, height: 750 }, deviceScaleFactor: 2 });
      await page.goto(pathToFileURL(file).href);
      await page.locator('#demo-forms').click();
      await page.evaluate(() => document.fonts.ready);
      pages[variant] = page;
    }
    const stages = { reset: '', rows5: Array(5).fill('123').join('\n'), rows10: Array(10).fill('123').join('\n'),
      soft95: '123 '.repeat(95), mixed: '123 '.repeat(30) + '\n456' };
    async function measure(page) {
      const sample = {};
      for (const width of [850, 390]) {
        await page.setViewportSize({ width, height: 750 });
        for (const [stage, value] of Object.entries(stages)) {
          sample[width + '-' + stage] = await page.evaluate(async value => {
            const field = document.querySelector('.exercise textarea');
            const before = performance.memory.usedJSHeapSize;
            const start = performance.now();
            field.value = value;
            field.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText' }));
            const height = field.getBoundingClientRect().height;
            const layoutMs = performance.now() - start;
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
            const settledMs = performance.now() - start;
            const scope = field.closest('.exercise');
            return {height, layoutMs, settledMs, heapDelta: performance.memory.usedJSHeapSize - before,
              controls: Array.from(scope.querySelectorAll('input,textarea,button')).filter(el => el.offsetWidth > 0).length};
          }, value);
        }
      }
      return sample;
    }
    const pairs = [];
    for (let index = 0; index < 9; index++) {
      const row = {};
      const order = index % 2 ? ['candidate', 'before'] : ['before', 'candidate'];
      for (const variant of order) row[variant] = await measure(pages[variant]);
      if (index >= 2) pairs.push(row);
    }
    fs.writeFileSync(path.resolve(output), JSON.stringify({ baseline:'d01edf8', browser:browser.version(),
      widths:[850,390], dpr:2, warmups:2, stages, pairs }, null, 2) + '\n');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
