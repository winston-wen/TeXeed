'use strict';

const {writeFileSync} = require('node:fs');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/performance-fixtures/ai-formula-followup-spacing.json');

async function sample(page, cdp) {
  await page.evaluate(() => {
    window.returnSample = null;
    document.getElementById('branch-origin-return').addEventListener('click', () => {
      const start = performance.now();
      setTimeout(() => {
        const eventToTimerMs = performance.now() - start;
        requestAnimationFrame(() => requestAnimationFrame(() => {
          const reader = document.getElementById('reader');
          const clip = reader.getBoundingClientRect();
          const visible = control => {
            const box = control.getBoundingClientRect();
            return box.width > 0 && box.top < clip.bottom && box.bottom > clip.top;
          };
          window.returnSample = {eventToTimerMs, settledMs: performance.now() - start,
            visibleControls: [...reader.querySelectorAll('button,[role=button]')].filter(visible).length};
        }));
      });
    }, {capture: true, once: true});
  });
  await cdp.send('HeapProfiler.collectGarbage');
  await cdp.send('HeapProfiler.startSampling', {samplingInterval: 4096,
    includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true});
  await page.locator('#branch-origin-return').click();
  await page.waitForFunction(() => window.returnSample);
  const {profile} = await cdp.send('HeapProfiler.stopSampling');
  return {...await page.evaluate(() => window.returnSample),
    sampledBytes: profile.samples.reduce((total, item) => total + item.size, 0)};
}

async function trial(browser, entry) {
  const page = await browser.newPage({viewport: {width: 780, height: 727}});
  try {
    await page.goto(pathToFileURL(path.resolve(entry)).href + '?test=1');
    await page.evaluate(async fixture => {
      await document.fonts.ready;
      newConversation();
      const chat = current();
      chat.title = fixture.title;
      chat.permission = '只读';
      chat.turns = fixture.turns.map((item, i) => ({...item, id: 'formula-' + (i + 1),
        sentAt: '2026-12-07T13:45:00+08:00', answeredAt: '2026-12-07T13:45:06+08:00'}));
      chat.draft = '保留父会话未发送草稿';
      renderConversation();
    }, fixture);
    const cdp = await page.context().newCDPSession(page);
    const result = [];
    for (const selector of ['.equation > .math', '.equation-number']) {
      await page.locator(`#formula-${fixture.formulaTurn} ${selector}`).click({button: 'right'});
      await page.locator('#branch-conversation').click();
      await page.locator('#branch-origin-return').waitFor();
      result.push(await sample(page, cdp));
    }
    return result;
  } finally {
    await page.close();
  }
}

(async () => {
  const [before, output, baseline = '72ad304b'] = process.argv.slice(2);
  const browser = await chromium.launch({executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const entries = {before, candidate: path.join(__dirname, 'index.html')};
    const pairs = [];
    for (let i = 0; i <= 7; i++) {
      const pair = {};
      const versions = Object.keys(entries);
      for (const name of i % 2 ? versions.reverse() : versions) pair[name] = await trial(browser, entries[name]);
      if (i) pairs.push(pair);
    }
    writeFileSync(output, JSON.stringify({baseline, chromium: browser.version(), pairs}, null, 2) + '\n');
  } finally {
    await browser.close();
  }
})().catch(error => {console.error(error); process.exitCode = 1;});
