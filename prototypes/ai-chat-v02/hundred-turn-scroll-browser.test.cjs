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
        const first = [...anchors].find(node => node.getBoundingClientRect().bottom > top + 2);
        const rect = Element.prototype.getBoundingClientRect;
        let reads = 0, position;
        Element.prototype.getBoundingClientRect = function() { reads++; return rect.call(this); };
        try { position = readingPosition(); }
        finally { Element.prototype.getBoundingClientRect = rect; }
        return {matches: position.anchor === first.id && position.offset === first.getBoundingClientRect().top - top, reads};
      });
    });
    assert(samples.every(sample => sample.matches && sample.reads <= 20), JSON.stringify(samples));
    await page.evaluate(() => {
      const turns = current().turns = current().turns.slice(0, 11);
      turns[0].answer = turns[0].answer.repeat(9);
      turns.slice(3, 7).forEach(t => t.collapsed = true);
      renderConversation();
    });
    await page.waitForFunction(() => !restoring);
    const reader = page.locator('#reader');
    await reader.hover();
    await reader.evaluate(area => {
      const row = area.querySelectorAll('.turn')[7];
      area.scrollTop += row.getBoundingClientRect().top - area.getBoundingClientRect().top;
    });
    const measure = () => reader.evaluate(area => [area.scrollTop, area.scrollHeight,
      area.querySelectorAll('.turn')[7].getBoundingClientRect().top]);
    let previous = await measure();
    for (const delta of [-192, 144, -144, 192]) {
      await page.mouse.wheel(0, delta);
      await page.waitForFunction(y => Math.abs($('reader').scrollTop - y) <= 1, previous[0] + delta);
      await page.waitForTimeout(150);
      const next = await measure();
      assert.equal(previous[1], next[1]);
      assert(Math.abs(next[2] - previous[2] + delta) <= 1);
      previous = next;
    }
    if (process.env.TEXEED_SCROLL_SCREENSHOT) await page.locator('#reader').screenshot({path: process.env.TEXEED_SCROLL_SCREENSHOT});
    console.log('PASS: restored anchors match the first visible paragraph across 100 expanded turns', samples);
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
