'use strict';
const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [previous, output, baseline = 'bc841e1c', selector = '.exercise-single-full'] = process.argv.slice(2);
  const leadingProse = process.argv.includes('--leading-prose');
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
        await page.setViewportSize({ width: 1000, height: 800 });
        await page.evaluate(async leading => {
          branchDemo.reset();
          document.querySelector('#demo-forms').click();
          if (leading) {
            const field = document.querySelector('.exercise-single-full');
            const label = field.parentElement;
            const prose = document.createElement('p');
            prose.textContent = '这是练习后的首段正文。';
            label.querySelector('.exercise-single-caption').remove();
            field.closest('.exercise').prepend(label, prose);
          }
          await document.fonts.ready;
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        }, leadingProse);
        await cdp.send('HeapProfiler.collectGarbage');
        await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
          includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
        const cpu = async () => (await cdp.send('Performance.getMetrics')).metrics
          .find(({ name }) => name === 'TaskDuration').value * 1000;
        const before = await cpu();
        const start = await page.evaluate(selector => {
          const field = document.querySelector(selector);
          const started = performance.now();
          field.focus();
          field.value = 'answer 27';
          field.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText' }));
          const wide = field.getBoundingClientRect().width;
          return { started, width: wide, dispatchMS: performance.now() - started };
        }, selector);
        await page.setViewportSize({ width: 720, height: 800 });
        const finish = await page.evaluate(async selector => {
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          const field = document.querySelector(selector);
          const inputs = [...document.querySelectorAll('.exercise :is(input,textarea,button)')];
          const clip = document.querySelector('#reader').getBoundingClientRect();
          const visibleControls = inputs.filter(input => {
            const rect = input.getBoundingClientRect();
            return rect.height && rect.width && rect.top < clip.bottom && rect.bottom > clip.top &&
              rect.left < clip.right && rect.right > clip.left && getComputedStyle(input).visibility === 'visible';
          }).length;
          const box = field.getBoundingClientRect();
          const next = field.parentElement.nextElementSibling.getBoundingClientRect();
          return { end: performance.now(), width: box.width, focused: document.activeElement === field,
            value: field.value, visibleControls, paragraphGap: next.top - box.bottom };
        }, selector);
        const cpuMS = await cpu() - before;
        const { profile } = await cdp.send('HeapProfiler.stopSampling');
        assert(finish.width < start.width && finish.focused && finish.value === 'answer 27');
        pair[key] = { dispatchMS: start.dispatchMS, settledMS: finish.end - start.started, cpuMS, paragraphGap: finish.paragraphGap,
          sampledBytes: profile.samples.reduce((acc, sample) => acc + sample.size, 0), visibleControls: finish.visibleControls };
      }
      if (i >= 2) pairs.push(pair);
    }
    writeFileSync(output, JSON.stringify({ baseline, chromium: browser.version(), selector, leadingProse,
      scenario: 'Focus and edit the same single-line practice field in branching.html; shrink viewport from 1000×800 to 720×800; two animation frames after resize. Two warmups, seven alternating pairs. V8 heap sampling interval 4,096 bytes; CSS/native allocations not included.', pairs }, null, 2) + '\n');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
