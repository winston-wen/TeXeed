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
    page.setDefaultTimeout(6500);
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(({turns, time, answerDelaySeconds}) => {
      const c = current();
      c.draft = '保留原稿';
      c.turns = turns.map(({id, prompt, answer}) => ({
        id, question: prompt, prompt, answer, segments: [], sentAt: time,
        answeredAt: new Date(Date.parse(time) + answerDelaySeconds * 1000).toISOString()
      }));
      renderConversation();
    }, fixture);

    const footer = page.locator('#context-citing .turn-footer');
    const popup = page.locator('#reply-footer-menu');
    const labels = ['整理这一轮', '请 AI 改这一轮', '编辑历史'];
    for (const [width, height] of fixture.windowTargetsDIP) {
      await page.setViewportSize({width, height});
      await footer.evaluate(element => element.scrollIntoView({block: 'center', inline: 'nearest'}));
      await page.waitForTimeout(260);
      const locations = await footer.evaluate(el => {
        const box = el.getBoundingClientRect();
        const stamp = el.querySelector('time').getBoundingClientRect();
        return [
          [stamp.left + stamp.width / 2, stamp.top + stamp.height / 2],
          [box.left + box.width * 0.8, stamp.top + stamp.height / 2],
          [box.left + 40, stamp.bottom + 4],
          [box.left + box.width * 0.6, box.bottom - 0.5]
        ];
      });
      await page.evaluate(() => {
        const paragraph = document.querySelector('#context-citing .answer p');
        const range = document.createRange();
        range.setStart(paragraph.firstChild, 1);
        range.setEnd(paragraph.firstChild, 5);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
      });
      for (const [x, y] of locations) {
        assert.equal(await footer.evaluate((element, point) =>
          document.elementFromPoint(...point)?.closest('.turn-footer') === element, [x, y]), true);
        await page.mouse.click(x, y, {button: 'right'});
        assert.deepEqual(await popup.locator('button:visible').allTextContents(), labels);
        assert.equal(await page.evaluate(() => getSelection().toString()), '收到引用');
        await page.keyboard.press('Escape');
      }
      await footer.focus();
      await page.keyboard.press('Shift+F10');
      assert.deepEqual(await popup.locator('button:visible').allTextContents(), labels);
      await page.keyboard.press('Escape');
      await page.locator('#context-citing .answer p').click({button: 'right'});
      assert.equal(await popup.isHidden(), true);
      assert.equal(await page.locator('#revise-here').textContent(), '整理这一段');
      await page.keyboard.press('Escape');
    }
    await footer.locator('time').click({button: 'right'});
    await popup.getByRole('menuitem', {name: '整理这一轮'}).click();
    await page.locator('#context-citing .revision-editor').waitFor();
    assert.equal(await page.locator('#composer').inputValue(), '保留原稿');
    console.log('PASS reply footer native-style hit scope, keyboard, separate revision menu and unchanged draft');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
