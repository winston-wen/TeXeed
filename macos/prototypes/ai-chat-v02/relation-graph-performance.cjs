'use strict';

const fs = require('node:fs');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/performance-fixtures/ai-conversation-graph.json');

async function trial(browser, entry) {
  const page = await browser.newPage({viewport: {width: 620, height: 809}});
  try {
    await page.goto(pathToFileURL(path.resolve(entry)).href + '?test=1');
    await page.evaluate(async fixture => {
      await document.fonts.ready;
      state.conversations = fixture.map(({parent, ...node}) => ({...node, turns: [], entries: [], next: 1,
        ...(parent ? {branchSource: {parentId: parent}} : {})}));
      openConversation('root');
      document.getElementById('branch-relations').addEventListener('click', () => {
        const start = performance.now();
        setTimeout(() => {
          const dispatchMs = performance.now() - start;
          requestAnimationFrame(() => requestAnimationFrame(() => {
            const graph = document.getElementById('relation-canvas');
            const clip = graph.parentElement.getBoundingClientRect();
            const controls = [...graph.querySelectorAll('button')].filter(node => {
              const bounds = node.getBoundingClientRect();
              return bounds.left < clip.right && bounds.right > clip.left &&
                     bounds.top < clip.bottom && bounds.bottom > clip.top;
            });
            window.graphSample = {dispatchMs, settledMs: performance.now() - start, visibleControls: controls.length};
          }));
        });
      }, {capture: true, once: true});
    }, fixture);
    const cdp = await page.context().newCDPSession(page);
    await cdp.send('HeapProfiler.collectGarbage');
    await cdp.send('HeapProfiler.startSampling', {samplingInterval: 4096,
      includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true});
    await page.locator('#branch-relations').click();
    await page.waitForFunction(() => window.graphSample);
    const {profile} = await cdp.send('HeapProfiler.stopSampling');
    return {...await page.evaluate(() => window.graphSample),
      sampledBytes: profile.samples.reduce((sum, sample) => sum + sample.size, 0)};
  } finally {
    await page.close();
  }
}

(async () => {
  const [before, output, baseline = '32835a40'] = process.argv.slice(2);
  const browser = await chromium.launch({executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const entries = {before, candidate: path.join(__dirname, 'index.html')};
    const pairs = [];
    for (let experiment = 0; experiment <= 7; experiment++) {
      const keys = Object.keys(entries), pair = {};
      for (const key of experiment % 2 ? keys.reverse() : keys) pair[key] = await trial(browser, entries[key]);
      if (experiment) pairs.push(pair);
    }
    fs.writeFileSync(output, JSON.stringify({baseline, chromium: browser.version(), pairs}, null, 2) + '\n');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
