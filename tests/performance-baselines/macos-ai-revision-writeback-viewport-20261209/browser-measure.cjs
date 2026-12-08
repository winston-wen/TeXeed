'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const {revisionWhileReading} = require('../../../prototypes/ai-chat-v02/related-revision-browser.test.cjs');
const [baseline, candidate, output] = process.argv.slice(2);

(async () => {
  const browser = await chromium.launch({headless: true, executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const variants = [['baseline', baseline], ['candidate', candidate]];
    const pairs = [];
    for (let index = 0; index < 9; index++) {
      const pair = {};
      for (const [label, file] of index % 2 ? [...variants].reverse() : variants) {
        pair[label] = await revisionWhileReading(browser, file, true);
      }
      const measured = pair.candidate;
      assert(Math.abs(measured.after - measured.before) < .5, JSON.stringify(pair));
      assert.equal(measured.focus, true);
      assert.equal(measured.selection, '无关答复的第 18 段。');
      if (index >= 2) pairs.push(pair);
    }
    fs.writeFileSync(output, JSON.stringify({chromium: browser.version(), viewport: [970, 790], pairs}, null, 2) + '\n');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
