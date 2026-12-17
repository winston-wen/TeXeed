'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs'), path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
  try {
    const screenshots = process.env.TEXEED_COMPOSER_SCREENSHOTS;
    if (screenshots) fs.mkdirSync(screenshots, { recursive:true });
    for (const width of [1200, 640, 420, 320]) {
      const page = await browser.newPage({ viewport:{ width, height:850 } }), errors = [];
      page.on('pageerror', e => errors.push(e.message));
      await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
      await page.locator('#composer').fill('保留这份草稿');
      await page.reload();
      assert.equal(await page.locator('#composer').inputValue(), '保留这份草稿');
      await page.evaluate(() => document.fonts.ready);
      const coords = await page.evaluate(() => {
        const rect = s => document.querySelector(s).getBoundingClientRect();
        const c = rect('.composer-shell'), chat = rect('#chat'), reader = rect('#reader'), input = rect('#composer');
        const range = document.createRange();
        range.selectNodeContents(document.querySelector('.question-text'));
        const first = range.getClientRects()[0];
        return {
          left:c.left, right:c.right, bottom:c.bottom, chatBottom:chat.bottom, readBottom:reader.bottom,
          top:c.top, inputLeft:input.left, firstLeft:first.left, radius:getComputedStyle(document.querySelector('.composer-shell')).borderRadius
        };
      });
      assert.equal(coords.left, 0);
      assert.equal(coords.right, width);
      assert.equal(coords.bottom, coords.chatBottom);
      assert(coords.readBottom <= coords.top+1);
      assert(Math.abs(coords.inputLeft-coords.firstLeft)<2, JSON.stringify(coords));
      assert.equal(coords.radius, '0px');
      assert(await page.evaluate(() => {
        const strip = document.querySelector('.composer-references'), editor = document.querySelector('.composer-shell');
        return getComputedStyle(strip).backgroundColor === getComputedStyle(editor).backgroundColor &&
          strip.offsetWidth === editor.offsetWidth;
      }), 'Reference strip should match the full composer background');
      for (const focused of [true, false]) {
        await page.locator(focused ? '#composer' : '#entries-button').focus();
        const lines = await page.evaluate(() => {
          const strip = getComputedStyle(document.querySelector('.composer-references'));
          const editor = getComputedStyle(document.querySelector('.composer-shell'));
          const ctx = document.createElement('canvas').getContext('2d');
          const hex = color => (ctx.fillStyle = color.trim(), ctx.fillStyle);
          return [strip.borderTopColor, editor.borderTopColor, ...['--focus', '--guide', '--line']
            .map(key => strip.getPropertyValue(key))].map(hex);
        });
        const [top, inner, focus, guide, line] = lines;
        assert.equal(top, focused ? focus : guide);
        assert.equal(inner, line);
        if (screenshots && focused) await page.screenshot({ path:path.join(screenshots,'composer-focused-'+width+'.png') });
      }
      const refs = await page.locator('#entries-button').boundingBox();
      assert(refs.y >= coords.readBottom-1 && refs.y+refs.height <= coords.top+1);
      assert.deepEqual(await page.locator('#options button').allTextContents(), ['刷新模型','AI 设置']);
      const right = await Promise.all(['.usage','#composer-workspace','#model','#send'].map(s => page.locator(s).boundingBox()));
      assert(right.every((r,i) => r && r.width>0 && r.x>=0 && r.x+r.width<=width &&
        (i===0 || r.x>=right[i-1].x+right[i-1].width-1)), JSON.stringify(right));
      if (screenshots) await page.screenshot({ path:path.join(screenshots,'composer-'+width+'.png') });
      await page.locator('.composer-resize').focus();
      await page.keyboard.press('ArrowUp');
      const resized = await page.locator('.composer-shell').boundingBox();
      assert(Math.abs(resized.y+resized.height-850)<1);
      assert.equal(await page.locator('#composer').inputValue(), '保留这份草稿');
      assert.deepEqual(errors, []);
      await page.close();
    }
    console.log('PASS composer grid, controls, references, alignment, resizing and draft persistence');
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exitCode=1; });
