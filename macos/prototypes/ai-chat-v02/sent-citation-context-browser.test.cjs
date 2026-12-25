'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/TeXeed.Mac.Tests/ai_footer_context_native/fixture.json');

(async () => {
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.TEXEED_BROWSER_PATH ? {executablePath: process.env.TEXEED_BROWSER_PATH} : {})
  });
  try {
    const page = await browser.newPage({viewport: {width: 620, height: 850}});
    const url = pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1';
    await page.goto(url);
    await page.evaluate(({turns}) => {
      const c = current();
      c.draft = '保留原稿';
      c.turns = turns.map(({id, prompt, answer, sentReference}) => ({
        id, question: prompt, prompt, answer, segments: [],
        annotations: sentReference ? [{id: sentReference.id, title: 'AI 回答批注',
          question: sentReference.question, quote: sentReference.quote, sources: [], pdf: []}] : []
      }));
      const last = c.turns.at(-1);
      c.turns.push({...last, id: 'context-citing-only', prompt: '', question: '',
        annotations: [{...last.annotations[0], id: 'context-citation-only'}]});
      renderConversation();
      persist();
    }, fixture);
    const currentCopy = () => page.evaluate(() => {
      Object.defineProperty(navigator, 'clipboard', {configurable: true, value: {writeText: async value => {
        window.testCopy = value;
      }}});
    });
    await currentCopy();
    const menu = page.locator('#question-citation-menu');
    const labels = ['为所选内容添加标签', '复制', '全选'];
    async function selectSubstring(locator, word) {
      return locator.evaluate((node, text) => {
        const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
          const at = walker.currentNode.textContent.indexOf(text);
          if (at < 0) continue;
          const range = document.createRange();
          range.setStart(walker.currentNode, at);
          range.setEnd(walker.currentNode, at + text.length);
          getSelection().removeAllRanges();
          getSelection().addRange(range);
          const rect = range.getBoundingClientRect();
          return {x: rect.left + rect.width / 2, y: rect.top + rect.height / 2};
        }
        throw Error('Missing ' + text);
      }, word);
    }
    async function openAt(point) {
      await page.mouse.click(point.x, point.y, {button: 'right'});
      assert.deepEqual(await menu.locator('button:visible').allTextContents(), labels);
    }
    for (const [width, height] of fixture.windowTargetsDIP) {
      await page.setViewportSize({width, height});
      const block = page.locator('#context-citing-citations');
      const sent = block.locator('.sent-summary');
      await sent.scrollIntoViewIfNeeded();
      await page.waitForTimeout(220);
      const number = await selectSubstring(sent, '1.');
      await page.evaluate(() => getSelection().collapseToStart());
      await openAt(number);
      assert.equal(await page.locator('#bookmark-citation').isDisabled(), true);
      assert.equal(await page.locator('#copy-citation').isDisabled(), true);
      await page.locator('#select-citations').click();
      assert.equal(await page.evaluate(() => getSelection().toString()), '1. ' + fixture.quote);
      await openAt(number);
      await page.locator('#copy-citation').click();
      assert.equal(await page.evaluate(() => window.testCopy), fixture.quote + '\n');

      const other = await selectSubstring(sent, '自然折行');
      await selectSubstring(sent, '清晨开始');
      await openAt(other);
      assert.equal(await page.evaluate(() => getSelection().toString()), '清晨开始');
      await page.locator('#copy-citation').click();
      assert.equal(await page.evaluate(() => window.testCopy), '清晨开始');

      await page.locator('#reader').focus();
      await selectSubstring(sent, '清晨开始');
      await page.keyboard.press('Shift+F10');
      assert.deepEqual(await menu.locator('button:visible').allTextContents(), labels);
      await page.locator('#copy-citation').click();
      assert.equal(await page.evaluate(() => window.testCopy), '清晨开始');

      const prompt=await selectSubstring(page.locator('#context-citing .question-text'), '复核这段');
      await openAt(number);
      assert.equal(await page.locator('#copy-citation').isEnabled(), true);
      assert.equal(await page.evaluate(() => getSelection().toString()), '清晨开始');
      await page.locator('#copy-citation').click();
      assert.equal(await page.evaluate(() => window.testCopy), '清晨开始');
      await openAt(prompt);
      assert.equal(await page.evaluate(() => getSelection().toString()), '复核这段');
      await page.keyboard.press('Escape');
    }
    for (const [id, scope, title] of [
      ['context-citing', '@question:1', '带提问的引文标签'],
      ['context-citing-only', '@question:0', '仅引文标签']
    ]) {
      const block = page.locator('#' + id + '-citations');
      await block.scrollIntoViewIfNeeded();
      await page.waitForTimeout(220);
      await openAt(await selectSubstring(block.locator('.sent-summary'), '清晨开始'));
      await page.locator('#bookmark-citation').click();
      await page.locator('#bookmark-name').fill(title);
      await page.locator('#bookmark-save').click();
      assert.deepEqual(await page.evaluate(name=>{
        const bookmark=current().bookmarks.find(item=>item.name===name);
        return [bookmark.turn,bookmark.questionSegment,bookmark.quote,bookmark.offset];
      },title),[id,scope,'清晨开始',11]);
    }
    await page.reload();
    await page.waitForTimeout(240);
    for (const [id, title] of [['context-citing', '带提问的引文标签'], ['context-citing-only', '仅引文标签']]) {
      await page.evaluate(() => getSelection().removeAllRanges());
      await page.locator('#bookmark-ball').click();
      await page.locator('#bookmark-list').getByText(title).click();
      await page.waitForTimeout(220);
      assert.equal(await page.evaluate(() => getSelection().isCollapsed), true);
      assert.equal(await page.locator('#'+id+'-citations').evaluate(block=>{
        const rect=block.getBoundingClientRect(),reader=document.querySelector('#reader').getBoundingClientRect();
        return rect.bottom>reader.top&&rect.top<reader.bottom;
      }),true);
    }
    assert.equal(await page.locator('#composer').inputValue(), '保留原稿');
    console.log('PASS sent-citation scope, copy, numbered links, saved bookmarks and reload');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
