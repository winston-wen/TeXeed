'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const {resolve} = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const [before, after, output] = process.argv.slice(2);
const viewport = {width: 1000, height: 800};

async function measure(browser, file) {
  const page = await browser.newPage({viewport});
  try {
    await page.goto(pathToFileURL(resolve(file)).href);
    await page.locator('#demo-forms').click();
    await page.getByRole('textbox', {name: 'B 的 c', exact: true}).fill('夹具里的临时答案');
    await page.evaluate(() => {
      Object.defineProperty(navigator, 'clipboard', {configurable: true, value: {
        writeText: async text => { window.clipboardFixture = text; }
      }});
    });
    const cdp = await page.context().newCDPSession(page);
    await cdp.send('HeapProfiler.collectGarbage');
    await cdp.send('HeapProfiler.startSampling', {samplingInterval: 1024,
      includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true});
    const readings = await page.evaluate(async () => {
      const fixture = document.querySelector('.exercise-inline-cell');
      const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
      const reader = document.querySelector('.reader');
      const view = reader.getBoundingClientRect();
      const visibleControls = [...fixture.closest('.exercise').querySelectorAll('input,button,textarea,select')].filter(el => {
        const box = el.getBoundingClientRect();
        return box.height > 0 && box.width > 0 && box.bottom > view.top && box.top < view.bottom &&
          box.right > view.left && box.left < view.right;
      }).length;
      const samples = {visibleControls};
      for (const [name, cell, command] of [
        ['table', document.querySelector('.exercise tbody td'), '#context-copy'],
        ['cell', fixture, '#context-copy-paragraph']
      ]) {
        const point = cell.getBoundingClientRect(), start = performance.now();
        cell.dispatchEvent(new MouseEvent('contextmenu', {bubbles: true, cancelable: true, button: 2,
          clientX: point.left + 3, clientY: point.top + 3}));
        const menuControls = [...document.querySelectorAll('#context-menu button')].filter(el => !el.hidden).length;
        document.querySelector(command).click();
        const synchronousMs = performance.now() - start;
        await frame();
        await frame();
        samples[name] = {synchronousMs, settledMs: performance.now() - start, menuControls, text: window.clipboardFixture};
      }
      return samples;
    });
    const {profile} = await cdp.send('HeapProfiler.stopSampling');
    return {...readings, sampledBytes: profile.samples.reduce((total, sample) => total + sample.size, 0)};
  } finally {
    await page.close();
  }
}

(async () => {
  const browser = await chromium.launch({headless: true});
  try {
    const pairs = [];
    const versions = [['before', before], ['candidate', after]];
    for (let index = 0; index < 9; index++) {
      const pair = {};
      for (const [label, file] of index % 2 ? [...versions].reverse() : versions) {
        pair[label] = await measure(browser, file);
      }
      assert.equal(pair.candidate.cell.text, '约 {{text:Bc}}（输出）');
      assert.match(pair.candidate.table.text, /84\n\{\{text:Ba\}\}\n\{\{text:Bb\}\}\n约 \{\{text:Bc\}\}（输出）\n$/);
      if (index >= 2) pairs.push(pair);
    }
    fs.writeFileSync(output, JSON.stringify({chromium: browser.version(), viewport, pairs}, null, 2) + '\n');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
