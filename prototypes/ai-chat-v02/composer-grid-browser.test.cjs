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
        assert.equal(top, guide);
        const gutter = await page.locator('.composer-shell .line-numbers').evaluate(n => getComputedStyle(n).backgroundColor);
        assert.equal(gutter, focused ? 'rgb(51, 44, 44)' : 'rgba(0, 0, 0, 0)');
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
    const page = await browser.newPage({ viewport:{ width:850, height:760 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    const field = page.locator('#composer');
    await field.focus();
    await page.keyboard.insertText('￥');
    assert.equal(await field.inputValue(), '￥');
    await page.locator('#ai-menu-button').click();
    await page.locator('#ai-settings').click();
    const toggle = page.locator('#replace-currency');
    assert.equal(await toggle.isChecked(), false);
    await toggle.check();
    if (screenshots) await page.screenshot({ path:path.join(screenshots,'currency-option.png') });
    await page.reload();
    assert.equal(await toggle.isChecked(), true);
    await field.focus();
    await field.press('End');
    await page.keyboard.insertText('设￥x€为整数。');
    assert.equal(await field.inputValue(), '￥设$x$为整数。');
    const ime = await page.context().newCDPSession(page);
    await ime.send('Input.imeSetComposition',{text:'£',selectionStart:1,selectionEnd:1});
    assert.equal(await field.inputValue(), '￥设$x$为整数。£');
    await ime.send('Input.insertText',{text:'£'});
    await ime.detach();
    assert.equal(await field.inputValue(), '￥设$x$为整数。$');
    await page.evaluate(() => {
      current().turns = [{id:'svg', question:'图示', answer:'![示例图](assets/flight-comparison.svg)', segments:[]}];
      renderConversation();
    });
    const figure = page.locator('img.zoomable-image[alt="示例图"]').first();
    await figure.click({timeout:5000});
    await page.waitForFunction(() => document.querySelector('#image-viewer').open &&
      document.querySelector('#image-preview').naturalWidth > 0);
    const before = await page.locator('#image-preview').evaluate(image => image.width);
    await page.locator('#image-zoom-in').click();
    assert.ok(await page.locator('#image-preview').evaluate(image => image.width) > before);
    await page.locator('#image-close').click();
    console.log('PASS SVG answer and enlarged preview');
    await page.evaluate(() => {
      current().turns = [{id:'currency', question:'推导', answer:'设', segments:[]}];
      renderConversation();
    });
    await page.locator('[data-revise="currency"]').click();
    const words = page.locator('[data-id="currency-p0"] .words');
    await words.click();
    await page.keyboard.press('End');
    await page.keyboard.insertText('￥x￥');
    assert.equal(await words.textContent(), '设$x$');
    await page.close();
    console.log('PASS typed currency in draft, IME commit and in-place revision');

    console.log('PASS composer grid, controls, references, alignment, resizing and draft persistence');
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exitCode=1; });
