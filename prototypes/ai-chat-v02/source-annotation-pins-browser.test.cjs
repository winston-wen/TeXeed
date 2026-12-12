'use strict';

const assert = require('node:assert/strict');
const { pathToFileURL } = require('node:url');
const path = require('node:path');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 1100, height: 750 } });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=source-pins&test=1');
    const main = page.getByRole('button', { name: 'main.tex', exact: true });
    const other = page.getByRole('button', { name: 'parts/other.tex', exact: true });
    const pin = page.getByRole('button', { name: '源码批注 1', exact: true });
    const source = page.getByRole('textbox', { name: '源码编辑器', exact: true });
    const note = page.locator('#annotation-input');
    await pin.waitFor();
    const initial = await pin.boundingBox();
    await other.click();
    assert.equal(await pin.count(), 0);
    assert.match(await source.inputValue(), /First sentence/);
    await main.click();
    assert.deepEqual(await pin.boundingBox(), initial);
    await pin.click();
    assert.equal(await note.inputValue(), '原批注甲');
    assert.equal(await note.evaluate(input => input === document.activeElement && input.selectionStart === 4), true);
    await note.press('Escape');
    assert.equal(await note.evaluate(el=>el===document.activeElement),true);
    const popupBox=await page.locator('#annotation-editor').boundingBox();
    assert.equal(popupBox.width,340);
    assert.equal((await page.locator('#send-annotation').boundingBox()).width,58);
    await note.pressSequentially('乙');
    await note.press('Control+Enter');
    assert.equal(await note.isVisible(), false);
    const original = await source.inputValue();
    await source.fill('% preceding\n' + original);
    assert.equal((await pin.boundingBox()).y - initial.y, 24);
    await page.reload();
    await pin.waitFor();
    await pin.click();
    assert.equal(await note.inputValue(), '原批注甲乙');
    assert.equal(await page.locator('#composer').inputValue(), '保留主输入草稿');
    await source.fill('% First sentence.\n' + original);
    assert.equal(await pin.count(), 0);
    assert.deepEqual(errors, []);
    console.log('PASS source pin follows its unique original text and retains its existing annotation after switching tabs');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
