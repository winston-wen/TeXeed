'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [baseline, output, baselineControls = '0'] = process.argv.slice(2);
  const browser = await chromium.launch({executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const variants = {};
    for (const [name, entry] of Object.entries({before: baseline, after: path.join(__dirname, 'index.html')})) {
      const page = await browser.newPage({viewport: {width: 479, height: 795}});
      await page.goto(pathToFileURL(path.resolve(entry)).href + '?test=1');
      await page.evaluate(() => document.fonts.ready);
      const session = await page.context().newCDPSession(page);
      await session.send('Performance.enable');
      variants[name] = {page, session};
    }
    const pairs = [];
    for (let index = 0; index < 9; index++) {
      const pair = {};
      const order = index % 2 ? ['after', 'before'] : ['before', 'after'];
      for (const name of order) {
        const {page, session} = variants[name];
        await page.evaluate(() => {
          current().draft = '保留下一条问题草稿';
          current().turns = [
            {id: 'original-turn', question: '原题', answer: '请确认后继续。', segments: [],
              decision: {id: 'choice', question: '请选择说明方向。', options: ['看推导', '看例子'], draft: '看例子'}},
            {id: 'unrelated-turn', question: '另一个后来问题', answer: '另一个后来回答。', segments: []},
          ];
          renderConversation();
        });
        await session.send('HeapProfiler.collectGarbage');
        await session.send('HeapProfiler.startSampling', {samplingInterval: 4096,
          includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true});
        const cpu = async () => 1000 * (await session.send('Performance.getMetrics')).metrics.find(row => row.name === 'TaskDuration').value;
        const started = await cpu();
        const sample = await page.evaluate(async () => {
          $('original-turn').querySelector('[data-decision-action=confirm]').click();
          const began = performance.now();
          $('stop').click();
          const dispatchMs = performance.now() - began;
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          const settledMs = performance.now() - began;
          const footer = $('original-turn').querySelector('.answer-time');
          return {dispatchMs, settledMs, footerHeight: footer.getBoundingClientRect().height,
            controls: footer.querySelectorAll('button').length,
            stopped: footer.textContent.includes('用户中止'), draft: $('composer').value,
            selection: current().turns[0].decision?.draft || current().turns[0].decisions?.at(-1)?.answer};
        });
        const cpuMs = await cpu() - started;
        const {profile} = await session.send('HeapProfiler.stopSampling');
        assert.ok(sample.stopped);
        assert.equal(sample.draft, '保留下一条问题草稿');
        assert.equal(sample.selection, '看例子');
        assert.equal(sample.controls, name === 'after' ? 1 : Number(baselineControls));
        pair[name] = {...sample, cpuMs, sampledBytes: profile.samples.reduce((sum, row) => sum + row.size, 0)};
      }
      if (index >= 2) pairs.push(pair);
    }
    fs.writeFileSync(output, JSON.stringify({chromium: browser.version(), pairs}, null, 2) + '\n');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
