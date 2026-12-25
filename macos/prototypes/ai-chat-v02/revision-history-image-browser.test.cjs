'use strict';
const {picker,chooseHistoryVersion}=require('./history-picker-test.cjs');

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true,
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href);
    await page.evaluate(() => {
      const c = current();
      const asset = '![原图](assets/flight-comparison.svg)';
      const turn = { id: 'history-picture', question: '三次保存用了哪张图？',
        answer: '原答。\n\n' + asset + '\n\n图后标记。', segments: [] };
      const revision = (id, author, marker) => ({ id, author, at: '2026-12-06T00:00:00Z', rows: [
        { id: 'history-picture-p0', level: 0, parts: [marker] },
        { id: 'history-picture-p1', level: 0, parts: [{ ref: 'media:history-picture-p1:0' }] },
        { id: 'history-picture-p2', level: 0, parts: ['图后标记。'] }
      ] });
      turn.readingRevisions = [revision('user', '用户', '用户稿。'), revision('ai', 'AI', 'AI稿。')];
      c.turns = [turn];
      c.draft = '保留历史夹具草稿';
      c.reviewDraft = { legacy: '保留旧稿' };
      renderConversation();
      persist();
    });
    await page.reload();
    const ordinary = page.locator('#history-picture .answer');
    await ordinary.scrollIntoViewIfNeeded();
    const ordinaryImage = ordinary.getByAltText('原图');
    await ordinaryImage.evaluate(img => img.decode());
    const flow = await ordinaryImage.evaluate(img => {
      const viewport = img.closest('.answer').getBoundingClientRect();
      const picture = img.getBoundingClientRect();
      const row = img.parentElement.getBoundingClientRect();
      const x = picture.left + 4;
      return {
        top: picture.top - viewport.top, baseline: picture.bottom - row.top, height: row.height,
        projectedHit: document.elementFromPoint(x, viewport.top + 2) === img,
        hitAbove: document.elementFromPoint(x, viewport.top - 2) === img
      };
    });
    assert.ok(flow.top < 0 && flow.projectedHit && !flow.hitAbove, JSON.stringify(flow));
    assert.ok(Math.abs(flow.height - 28.125) <= 0.02 && Math.abs(flow.baseline - 22.175) <= 0.03);
    await ordinaryImage.focus();
    await page.keyboard.press('Enter');
    const preview = page.locator('#image-viewer');
    await preview.waitFor({ state: 'visible' });
    const initial = await preview.boundingBox();
    const viewport = await preview.locator('#image-viewport').boundingBox();
    assert.equal(initial.width, 1000);
    assert.ok(Math.abs(viewport.width - 955) < 0.03 && Math.abs(viewport.y - initial.y - 94.24) < 0.03);
    assert.equal(await page.evaluate(() => document.activeElement.id), 'image-close');
    for (const id of ['image-zoom-out', 'image-zoom-in', 'image-fit', 'image-actual', 'image-close']) {
      await page.keyboard.press('Tab');
      assert.equal(await page.evaluate(() => document.activeElement.id), id);
    }
    await preview.getByRole('button', { name: '最大化' }).click();
    assert.equal((await preview.boundingBox()).height, 800);
    await preview.locator('#image-actual').click();
    for (let i = 0; i < 6; i++) await page.keyboard.press('+');
    await preview.locator('#image-viewport').hover();
    await page.mouse.wheel(40, 50);
    const previewState = () => page.evaluate(() => {
      const viewport = document.getElementById('image-viewport');
      return {left: viewport.scrollLeft, top: viewport.scrollTop, focus: document.activeElement.id,
        scale: document.getElementById('image-scale').textContent};
    });
    await page.waitForFunction(() => {
      const viewport = document.getElementById('image-viewport');
      return viewport.scrollLeft > 0 && viewport.scrollTop > 0;
    });
    const beforeMinimize = await previewState();
    assert.equal(beforeMinimize.focus, 'image-actual');
    await preview.getByRole('button', { name: '最小化' }).click();
    assert.equal((await preview.boundingBox()).height, 29);
    await preview.getByRole('button', { name: '还原最小化窗口' }).click();
    assert.equal((await preview.boundingBox()).height, 800);
    assert.deepEqual(await previewState(), beforeMinimize);
    await preview.getByRole('button', { name: '关闭图片窗口' }).click();
    await preview.waitFor({ state: 'hidden' });
    assert.equal(await ordinaryImage.evaluate(img => document.activeElement === img), true);
    const footer = page.locator('#history-picture .turn-footer');
    await footer.click({ button: 'right' });
    await page.getByRole('menuitem', { name: '编辑历史', exact: true }).click();
    const history = page.getByRole('dialog', { name: '本轮版本历史' });
    const select = picker(history);
    assert.equal(await select.getAttribute('data-version'), '2');
    const image = history.getByAltText('原图');
    for (const [index, marker] of [['2', 'AI稿。'], ['1', '用户稿。'], ['0', '原答。'], ['2', 'AI稿。']]) {
      await chooseHistoryVersion(history,index);
      await image.evaluate(img => img.decode());
      const imageBounds = await image.boundingBox();
      const before = await history.getByText(marker, { exact: true }).boundingBox();
      const after = await history.getByText('图后标记。', { exact: true }).boundingBox();
      const anchor = await history.locator('.history-picture-anchor').boundingBox();
      assert.equal(await image.getAttribute('src'), 'assets/flight-comparison.svg');
      assert.ok(imageBounds.width > 0 && imageBounds.y < before.y && after.y > anchor.y);
      assert.ok(Math.abs(anchor.height - 28.125) <= 0.02);
      assert.ok(Math.abs(imageBounds.y + imageBounds.height - anchor.y - 22.175) <= 0.03);
      assert.ok(Math.abs(after.y - anchor.y - 38.125) <= 0.03);
    }
    await history.getByRole('button', { name: '关闭' }).click();
    assert.equal(await page.locator('#composer').inputValue(), '保留历史夹具草稿');
    assert.equal(await page.evaluate(() => current().reviewDraft.legacy), '保留旧稿');

    let release;
    const heldRequest = new Promise(resolve => { release = resolve; });
    await page.route('https://texeed.fixture/held.png', async route => {
      await heldRequest;
      await route.fulfill({ status: 404, body: '' });
    });
    await page.evaluate(() => {
      const c = current();
      const before = Array.from({ length: 6 }, (_, i) => '图前标记 ' + i + '。').join('\n\n');
      const alt = ('混排长描述 alpha beta gamma 123。').repeat(12);
      const table = '\n\n| 窄列 | 宽列 |\n| --- | --- |\n| ![窄单元格 TableCell A1 彩色量块](https://texeed.fixture/held.png) | '+ '校验表格宽度'.repeat(4) +' |';
      c.turns = [{ id: 'status-picture', question: '图片加载状态',
        answer: before + '\n\n![' + alt + '](https://texeed.fixture/held.png)\n\n图后标记。'+table, segments: [] }];
      renderConversation();
    });
    const status = page.locator('#status-picture .reading-picture-anchor');
    await status.scrollIntoViewIfNeeded();
    assert.match(await status.getAttribute('data-picture-status'), / · 正在读取图片$/);
    const geometry = () => status.evaluate(anchor => ({
      y: anchor.closest('.passage').nextElementSibling.getBoundingClientRect().top,
      height: anchor.getBoundingClientRect().height,
      position: getComputedStyle(anchor, '::before').position,
      sourceCopy: serializeReadingClipboard(anchor)
    }));
    const held = await geometry();
    assert.equal(held.height, 28.125);
    assert.equal(held.position, 'absolute');
    assert.match(held.sourceCopy, /^\[图片\] 混排长描述/);
    assert.ok(!held.sourceCopy.includes('正在读取图片'));
    const cellStatus = page.locator('#status-picture td [data-picture-status]');
    await page.waitForFunction(() => {
      const status = document.querySelector('#status-picture td [data-picture-status]');
      return status?.closest('table').style.getPropertyValue('--picture-table-width');
    });
    assert.ok(await cellStatus.evaluate(status => getComputedStyle(status).overflowX === 'clip' &&
      parseFloat(getComputedStyle(status, '::before').width) > status.getBoundingClientRect().width));
    release();
    await page.waitForFunction(() => document.querySelector('#status-picture .reading-picture-anchor')
      ?.dataset.pictureStatus?.endsWith('无法读取此图片格式或地址'));
    assert.deepEqual(await geometry(), held);
    assert.equal(await page.locator('#composer').inputValue(), '保留历史夹具草稿');
    console.log('PASS picture preview, history and draft; loading and HTTP failure keep the picture source and following text in place.');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
