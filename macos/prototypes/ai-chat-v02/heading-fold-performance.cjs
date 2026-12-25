'use strict';
const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [previous, output, baseline = 'f03ccf30'] = process.argv.slice(2);
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
  try {
    const pages = {};
    for (const [key, entry] of Object.entries({ before: previous, candidate: path.join(__dirname, 'index.html') })) {
      const page = await browser.newPage({ viewport: { width: 898, height: 850 } });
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
          current().turns = Array.from({ length: 6 }, (_, index) => ({
            id: 'prior-' + index, question: '较早的问题', answer: 'Earlier answer.', collapsed: true
          })).concat({ id:'mixed', question:'检查标题', answer:
            '# 主标题 $x^2$ 接公式\n\n正文公式 $a+b$ 再看 \\eqref{mark}\n\n## 子标题 $y_1$ 子段\n\n二级说明\n\n' +
            '$$a+b=c\\label{mark}$$\n\n# 文末标题\n\n' + '后文便于对齐。\n\n'.repeat(18) },
            { id:'next', question:'下一问', answer:'下一轮说明' });
          current().draft = '未发送的草稿';
          renderConversation();
          await document.fonts.ready;
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        });
        const heading = page.locator('#mixed h2 .heading-toggle').first();
        await heading.scrollIntoViewIfNeeded();
        await cdp.send('HeapProfiler.collectGarbage');
        await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
          includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
        const cpu = async () => (await cdp.send('Performance.getMetrics')).metrics.find(metric => metric.name === 'TaskDuration').value * 1000;
        const before = await cpu();
        const start = await page.evaluate(() => performance.now());
        await heading.click();
        assert.equal(await heading.getAttribute('aria-expanded'), 'false');
        await heading.click();
        assert.equal(await heading.getAttribute('aria-expanded'), 'true');
        const result = await page.evaluate(async () => {
          const dispatched = performance.now();
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          const clip = document.querySelector('#reader').getBoundingClientRect();
          const visibleElements = [...document.querySelectorAll('.heading-toggle, .equation-ref, .turn-footer')].filter(el => {
            const box = el.getBoundingClientRect();
            return box.width > 0 && box.top < clip.bottom && box.bottom > clip.top;
          }).length;
          return { dispatched, stable: performance.now(), visibleElements };
        });
        const cpuMs = await cpu() - before;
        const { profile } = await cdp.send('HeapProfiler.stopSampling');
        pair[key] = { dispatchMs: result.dispatched - start, settledMs: result.stable - start, cpuMs,
          sampledBytes: profile.samples.reduce((n, sample) => n + sample.size, 0), visibleElements: result.visibleElements };
      }
      if (i >= 2) pairs.push(pair);
    }
    writeFileSync(output, JSON.stringify({ baseline, chromium: browser.version(),
      scenario: 'Six folded turns and one mixed answer; click the h2 twice, then wait two animation frames. Two warmups and seven interleaved pairs.', pairs }, null, 2) + '\n');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
