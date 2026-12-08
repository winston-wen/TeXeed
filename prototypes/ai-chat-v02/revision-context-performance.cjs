'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [baseline, output] = process.argv.slice(2);
  const browser = await chromium.launch({executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const variants = {};
    for (const [name, entry] of Object.entries({before: baseline, after: path.join(__dirname, 'index.html')})) {
      const page = await browser.newPage({viewport: {width: 876, height: 795}});
      const session = await page.context().newCDPSession(page);
      await session.send('Performance.enable');
      await page.goto(pathToFileURL(path.resolve(entry)).href + '?test=1');
      await page.evaluate(async () => {
        await document.fonts.ready;
        current().draft = '保留既有草稿';
        current().turns = [{id: 'probe', question: '例子', segments: [],
          answer: '这一段可整理。\n\n$$w=x+1$$\n\n| 输入 | 输出 |\n| --- | --- |\n| 1 | 2 |'}];
        renderConversation();
      });
      const prose = page.locator('#probe .passage-body').first();
      await prose.scrollIntoViewIfNeeded();
      await page.waitForFunction(() => !restoring);
      await prose.click({button: 'right'});
      await page.getByRole('menuitem', {name: '整理这一段', exact: true}).click();
      variants[name] = {page, session};
    }
    const pairs = [];
    for (let index = 0; index < 9; index++) {
      const pair = {};
      for (const name of index % 2 ? ['after', 'before'] : ['before', 'after']) {
        const {page, session} = variants[name];
        pair[name] = {};
        for (const [kind, selector] of Object.entries({formula: '.equation', table: 'tbody td:first-child'})) {
          const target = page.locator('.revision-locked ' + selector).first();
          await target.scrollIntoViewIfNeeded();
          const box = await target.boundingBox();
          await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
          await page.evaluate(() => {
            getSelection().removeAllRanges();
            addEventListener('mousedown', event => { window.lockedContextStart = event.timeStamp; }, {capture: true, once: true});
          });
          await session.send('HeapProfiler.collectGarbage');
          await session.send('HeapProfiler.startSampling', {samplingInterval: 4096,
            includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true});
          const cpu = async () => 1000 * (await session.send('Performance.getMetrics')).metrics.find(item => item.name === 'TaskDuration').value;
          const start = await cpu();
          await page.mouse.down({button: 'right'});
          await page.mouse.up({button: 'right'});
          const sample = await page.evaluate(async () => {
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
            const menu = document.querySelector('.revision-menu.locked');
            return {elapsedMs: performance.now() - window.lockedContextStart,
              controls: menu?.querySelectorAll('button').length ?? 0,
              enabled: menu?.querySelectorAll('button:enabled').length ?? 0,
              height: menu?.getBoundingClientRect().height ?? 0, draft: $('composer').value};
          });
          const cpuMs = await cpu() - start;
          const {profile} = await session.send('HeapProfiler.stopSampling');
          assert.equal(sample.controls, kind === 'table' && name === 'before' ? 0 : 3);
          assert.equal(sample.enabled, sample.controls ? 1 : 0);
          assert.equal(sample.draft, '保留既有草稿');
          if (sample.controls) await page.keyboard.press('Escape');
          pair[name][kind] = {...sample, cpuMs, sampledBytes: profile.samples.reduce((sum, item) => sum + item.size, 0)};
        }
      }
      if (index >= 2) pairs.push(pair);
    }
    fs.writeFileSync(output, JSON.stringify({chromium: browser.version(), pairs}, null, 2) + '\n');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
