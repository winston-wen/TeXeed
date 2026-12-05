'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try {
  ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright'));
} catch {
  console.log('SKIP composer grid browser: Playwright unavailable');
  process.exit(0);
}

async function composerInk(page) {
  const shell = page.locator('.composer-shell > .code-editor');
  const image = (await shell.screenshot()).toString('base64');
  return page.evaluate(async image => {
    const editor = document.querySelector('.composer-shell > .code-editor');
    const field = editor.querySelector('textarea');
    const labels = [...editor.querySelectorAll('.line-numbers span')];
    const style = getComputedStyle(field);
    const screenshot = new Image();
    screenshot.src = 'data:image/png;base64,' + image;
    await screenshot.decode();
    const canvas = document.createElement('canvas');
    canvas.width = screenshot.width;
    canvas.height = screenshot.height;
    const context = canvas.getContext('2d');
    context.drawImage(screenshot, 0, 0);
    const pixels = context.getImageData(0, 0, canvas.width, canvas.height).data;
    const origin = editor.getBoundingClientRect();
    const scale = canvas.width / origin.width;
    function ink(left, right, top, bottom) {
      let upper = Infinity, lower = -Infinity;
      for (let x = Math.ceil(left * scale); x < Math.floor(right * scale); x++) {
        const background = pixels[x * 4];
        for (let y = Math.ceil(top * scale); y < Math.min(canvas.height, Math.floor(bottom * scale)); y++) {
          const red = pixels[(y * canvas.width + x) * 4];
          if (Math.abs(red - background) < 26) continue;
          upper = Math.min(upper, y);
          lower = Math.max(lower, y);
        }
      }
      return Number.isFinite(upper) ? [upper / scale, (lower + 1) / scale] : null;
    }
    const digitLeft = field.getBoundingClientRect().left - origin.left + parseFloat(style.paddingLeft);
    const rows = labels.map(label => {
      const rect = label.getBoundingClientRect();
      const top = Math.max(0, rect.top - origin.top);
      const bottom = top + parseFloat(style.lineHeight);
      const right = rect.right - origin.left;
      return {
        number: label.textContent,
        gutter: ink(Math.max(0, right - 12), right, top, bottom),
        text: ink(digitLeft, digitLeft + 11, top, bottom)
      };
    });
    return { rows, inputFont: style.font, gutterFont: getComputedStyle(labels[0]).font };
  }, image);
}

async function checkLineNumbers(page) {
  const field = page.locator('#composer');
  await field.fill('');
  await field.blur();
  await page.evaluate(() => document.fonts.ready);
  const empty = await composerInk(page);
  await field.fill('1\n2\n3');
  await field.blur();
  const typed = await composerInk(page);
  assert.equal(empty.gutterFont, empty.inputFont);
  assert.equal(typed.gutterFont, empty.gutterFont);
  assert.deepEqual(typed.rows.map(row => row.number), ['1', '2', '3']);
  for (const [index, row] of typed.rows.entries()) {
    assert.deepEqual(row.gutter, empty.rows[index].gutter, 'A reserved number moved when text was entered');
    assert(row.gutter && row.text, 'The actual screenshot must contain both digits');
    assert(row.gutter.every((edge, i) => Math.abs(edge - row.text[i]) <= 1), JSON.stringify(row));
  }
  await field.fill('');
  await field.blur();
  assert.deepEqual(await composerInk(page), empty);
}

async function checkNumericWrap(page) {
  const field = page.locator('#composer');
  const draft = '123 '.repeat(38);
  const size = width => field.evaluate((node, width) => { node.style.width = width ? width + 'px' : ''; }, width);
  const geometry = () => field.evaluate(node => {
    const style = getComputedStyle(node);
    const editor = node.closest('.code-editor');
    const outer = editor.getBoundingClientRect();
    const inner = node.getBoundingClientRect();
    return [parseFloat(style.paddingLeft), node.clientWidth - parseFloat(style.paddingRight),
      Math.max(0, node.scrollHeight - node.clientHeight), inner.top - outer.top, inner.height,
      outer.bottom - inner.bottom, editor.querySelector('.line-numbers').clientHeight];
  });
  await field.fill('');
  await size(320);
  assert.deepEqual(await geometry(), [2, 308, 0, 12, 60, 9, 60]);
  await field.fill(draft);
  assert.deepEqual(await geometry(), [2, 294, 40, 12, 60, 9, 60]);
  assert.equal(await field.evaluate(node => { node.scrollTop = 1000; return node.scrollTop; }), 40);
  await size(650);
  assert.deepEqual(await geometry(), [2, 638, 0, 12, 60, 9, 60]);
  assert.equal(await field.inputValue(), draft);
  await size(320);
  assert.deepEqual(await geometry(), [2, 294, 40, 12, 60, 9, 60]);
  await field.fill('');
  assert.deepEqual(await geometry(), [2, 308, 0, 12, 60, 9, 60]);
  await size(0);
}

async function checkFooterIcons(page) {
  for (const [id, size] of [['options-button', 16], ['send', 14]]) {
    const [button, glyph, stroke] = await page.locator('#' + id).evaluate(control => {
      const icon = control.querySelector('svg');
      return [control.getBoundingClientRect().toJSON(), icon.getBoundingClientRect().toJSON(),
        parseFloat(getComputedStyle(icon).strokeWidth)];
    });
    assert.deepEqual([button.width, button.height, glyph.width, glyph.height, stroke], [24, 24, size, size, 1.6]);
    assert(Math.abs(button.top + button.height / 2 - glyph.top - glyph.height / 2) < 0.25);
  }
}

(async () => {
  const browser = await chromium.launch({
    headless: true, ignoreDefaultArgs: ['--hide-scrollbars'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {})
  });
  try {
    for (const width of [1200, 420]) {
      const page = await browser.newPage({ viewport: { width, height: 850 }, deviceScaleFactor: 2 });
      const errors = [];
      page.on('pageerror', error => errors.push(error.message));
      await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
      await checkLineNumbers(page);
      if (width === 1200) await checkNumericWrap(page);
      await page.locator('#composer').fill('保留这份草稿');
      await checkFooterIcons(page);
      await page.reload();
      assert.equal(await page.locator('#composer').inputValue(), '保留这份草稿');
      const coords = await page.evaluate(() => {
        const rect = selector => document.querySelector(selector).getBoundingClientRect();
        const composer = rect('.composer-shell');
        const text = document.querySelector('.question-text');
        const range = document.createRange();
        range.selectNodeContents(text);
        return { left: composer.left, right: composer.right, bottom: composer.bottom, chatBottom: rect('#chat').bottom,
          readBottom: rect('#reader').bottom, top: composer.top, inputLeft: rect('#composer').left,
          firstLeft: range.getClientRects()[0].left, radius: getComputedStyle(document.querySelector('.composer-shell')).borderRadius };
      });
      assert.equal(coords.left, 0);
      assert.equal(coords.right, width);
      assert.equal(coords.bottom, coords.chatBottom);
      assert(coords.readBottom <= coords.top + 1);
      assert(Math.abs(coords.inputLeft - coords.firstLeft) < 2, JSON.stringify(coords));
      assert.equal(coords.radius, '0px');
      await page.locator('.composer-resize').focus();
      await page.keyboard.press('ArrowUp');
      const resized = await page.locator('.composer-shell').boundingBox();
      assert(Math.abs(resized.y + resized.height - 850) < 1);
      assert.equal(await page.locator('#composer').evaluate(field => field.clientHeight), 80);
      await page.keyboard.press('Home');
      assert.equal(await page.locator('#composer').evaluate(field => field.clientHeight), 60);
      assert.equal(await page.locator('#composer').inputValue(), '保留这份草稿');
      assert.deepEqual(errors, []);
      await page.close();
    }
    console.log('PASS composer grid, painted line numbers, resize and persistent drafts');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
