'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 950, height: 740 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
    await page.evaluate(() => {
      const conversation = current();
      conversation.turns = [];
      conversation.draft = '独立草稿';
      conversation.bookmarks = [];
      persist();
      const turn = { id: 'live-question-menu', prompt: '请核对实时提问。', question: '请核对实时提问。', segments: [] };
      conversation.turns.push(turn);
      running = { turn, selected: [], timers: [] };
      renderTurns();
    });
    const menu = page.locator('#question-citation-menu');
    const bookmark = page.locator('#bookmark-citation');

    async function rightClickQuestion() {
      const question = page.locator('#live-question-menu .question-text');
      await question.evaluate(node => {
        const range = document.createRange();
        range.selectNodeContents(node);
        const selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        const box = node.getBoundingClientRect();
        node.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2,
          clientX: box.left + 12, clientY: box.top + 8 }));
      });
      assert.equal(await menu.isVisible(), true);
      assert.deepEqual(await menu.locator('button').allTextContents(), ['为所选内容添加标签', '复制', '全选']);
      assert.equal(await page.locator('#copy-citation').isEnabled(), true);
      assert.equal(await page.locator('#select-citations').isEnabled(), true);
    }

    await rightClickQuestion();
    assert.equal(await bookmark.isDisabled(), true);
    assert.equal(await bookmark.getAttribute('title'), '提问正在保存，请稍后添加标签。');
    await page.evaluate(() => { closePopups(); persist(); });
    await rightClickQuestion();
    assert.equal(await bookmark.isEnabled(), true);
    await bookmark.click();
    await page.locator('#bookmark-name').fill('实时提问标签');
    await page.locator('#bookmark-save').click();
    assert.equal(await page.evaluate(() => current().bookmarks[0]?.name), '实时提问标签');

    await page.evaluate(() => {
      running.turn.annotations = [{ id: 'reference', title: '前文', quote: '原引文', question: '参考所选的内容' }];
      persist();
      renderTurns();
    });
    await rightClickQuestion();
    assert.equal(await bookmark.isDisabled(), true);
    assert.equal(await bookmark.getAttribute('title'), '带圈点的实时提问请在本轮结束后添加标签。');
    await page.locator('#select-citations').click();
    const selected = await page.evaluate(() => getSelection().toString());
    assert.match(selected, /请核对实时提问。/);
    assert.match(selected, /1\. 原引文/);
    assert.doesNotMatch(selected, /\[1\]/);

    await page.evaluate(() => { running = null; closePopups(); renderTurns(); });
    await rightClickQuestion();
    assert.equal(await bookmark.isEnabled(), true);
    assert.equal(await page.evaluate(() => current().draft), '独立草稿');
    console.log('PASS question context menu before checkpoint, after checkpoint and with sent references');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
