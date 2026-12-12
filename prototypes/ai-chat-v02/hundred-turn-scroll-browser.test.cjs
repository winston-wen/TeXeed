'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const page = await browser.newPage({viewport: {width: 1000, height: 800}});
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => {
      newConversation();
      current().turns = Array.from({length: 100}, (_, index) => {
        const paragraph = ('第' + (index + 1) + '轮正文。' + '沿着原文逐段核对推导条件。'.repeat(20)).slice(0, 200);
        return {id: 'long-' + index, question: '请解释这一步。', answer: Array(5).fill(paragraph).join('\n\n')};
      });
      renderConversation();
    });
    await page.waitForFunction(() => !restoring);
    const samples = await page.evaluate(() => {
      const area = $('reader');
      const anchors = area.querySelectorAll('.question,.passage,.fold-line');
      if (anchors.length !== 600) throw Error('Expected 100 questions and 500 answer paragraphs');
      return [0, .25, .5, .99, 1, .47].map(fraction => {
        area.scrollTop = fraction * (area.scrollHeight - area.clientHeight);
        const top = area.getBoundingClientRect().top;
        const first = [...$('thread').children].find(node => node.getBoundingClientRect().bottom > top);
        const rect = Element.prototype.getBoundingClientRect;
        let reads = 0, position;
        Element.prototype.getBoundingClientRect = function() { reads++; return rect.call(this); };
        try { position = readingPosition(); }
        finally { Element.prototype.getBoundingClientRect = rect; }
        return {matches: position.turnId === first.id && position.turnOffset === Math.max(0,top - first.getBoundingClientRect().top), reads};
      });
    });
    assert(samples.every(sample => sample.matches && sample.reads <= 9), JSON.stringify(samples));
    if (process.env.TEXEED_SCROLL_SCREENSHOT) await page.locator('#reader').screenshot({path: process.env.TEXEED_SCROLL_SCREENSHOT});
    console.log('PASS: viewport markers match the first visible turn across 100 expanded turns', samples);
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
