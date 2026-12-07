'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const fs = require('node:fs');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

async function seed(page, source) {
  await page.evaluate(async source => {
    await document.fonts.ready;
    const quote = '可点击的同轮追问';
    const choice = source === 'table'
      ? '含引用的表格。\n\n| 左列 | 右列 |\n| --- | --- |\n| ' + quote + ' | 保持格内内容 |'
      : '这是第一段，' + quote + '，这一行在来源轮。';
    current().turns = Array.from({ length: 9 }, (_, j) => ({
      id: 'turnlink-' + (j + 1), question: j === 2 ? '目标问题三' : '问题 ' + (j + 1),
      answer: j === 0 ? choice : ('轮次 ' + (j + 1) + ' 的正文。\n\n').repeat(7),
      answeredAt: '2026-12-07T00:00:00Z',
      collapsed: j >= 1 && j <= 3, foldGroup: j >= 1 && j <= 3 ? 'group-2-4' : undefined
    }));
    const origin = current().turns[0], destination = current().turns[2];
    const fixture = document.createElement('template');
    fixture.innerHTML = svgHtml(origin);
    const passage = [...fixture.content.querySelectorAll('.passage')].find(n => n.textContent.includes(quote));
    destination.annotations = [{ id: 'saved-reference', block: passage.id, quote }];
    current().draft = '未发送的草稿不能被跳转改动';
    $('composer').value = current().draft;
    renderTurns();
    $('reader').scrollTop = 0;
  }, source);
}

async function reading(page) {
  return page.evaluate(() => {
    const reader = $('reader'), target = $('turnlink-3-question'), focus = document.activeElement;
    return {
      targetY: target ? target.getBoundingClientRect().top - reader.getBoundingClientRect().top : null,
      scroll: reader.scrollTop,
      focus: focus.dataset.revisionRef || focus.id || (focus.matches('.answer') ? 'answer:' + focus.dataset.turn : focus.tagName),
      folded: current().turns.flatMap((turn, i) => turn.collapsed ? [[i + 1, turn.foldGroup || null]] : []),
      draft: $('composer').value
    };
  });
}

const sourceFocus = 'turn:turnlink-3:saved-reference';
const close = (value, expected, what) => assert(Math.abs(value - expected) <= 1, what + ': ' + value);

async function verify(page, kind) {
  await seed(page, kind);
  const button = page.locator('#turnlink-1 [data-open-turn="turnlink-3"]');
  assert.equal(await button.locator('xpath=ancestor::td').count(), kind === 'table' ? 1 : 0);
  assert.equal(await button.getAttribute('title'), '[3]');
  assert.equal(await button.getAttribute('aria-label'), '追问：[3]');
  const color = property => button.evaluate((el, property) => getComputedStyle(el)[property], property);
  assert.equal(await color('backgroundColor'), 'rgba(0, 0, 0, 0)');
  assert.equal(await color('color'), 'rgb(201, 121, 140)');
  assert.equal(await color('marginLeft'), '3px');
  assert(Math.abs(parseFloat(await color('height')) - 23.4) < .03);
  {
    await page.evaluate(() => { document.documentElement.dataset.theme = 'light'; });
    await button.hover();
    assert.equal(await color('backgroundColor'), 'rgb(221, 244, 255)');
    assert.equal(await color('color'), 'rgb(9, 105, 218)');
    await page.evaluate(() => { document.documentElement.dataset.theme = 'dark'; });
  }
  assert.equal(await color('backgroundColor'), 'rgb(75, 66, 66)');
  assert.equal(await color('borderRadius'), '4px');
  const originalScroll = (await reading(page)).scroll;
  await page.mouse.down();
  assert.equal(await color('opacity'), '0.7');
  assert.equal((await reading(page)).focus, sourceFocus);
  assert.equal((await reading(page)).scroll, originalScroll, 'mouse-down must not jump');
  await page.mouse.up();
  let now = await reading(page);
  close(now.targetY, 0, 'target row at the top after click');
  assert.equal(now.focus, sourceFocus);
  assert.deepEqual(now.folded, [[2, null], [4, null]]);
  assert.equal(now.draft, '未发送的草稿不能被跳转改动');
  for (const key of ['Enter', 'Space']) {
    await page.keyboard.press(key);
    now = await reading(page);
    close(now.targetY, 0, key + ' can activate an offscreen source');
    assert.equal(now.focus, sourceFocus);
  }
  const box = await page.locator('#reader').boundingBox();
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.wheel(0, 48);
  await page.waitForFunction(was => Math.abs($('reader').scrollTop - was - 48) <= 1, now.scroll);
  assert.equal((await reading(page)).focus, sourceFocus);
  await page.keyboard.down('Space');
  close((await reading(page)).scroll, now.scroll + 48, 'space-down only presses the source');
  assert.equal(await color('opacity'), '0.7');
  await page.keyboard.up('Space');
  close((await reading(page)).targetY, 0, 'space-up activates the source');
  await page.mouse.wheel(0, 48);
  await page.waitForFunction(was => Math.abs($('reader').scrollTop - was - 48) <= 1, now.scroll);
  await page.keyboard.press('Enter');
  now = await reading(page);
  close(now.targetY, 0, 'Enter returns to target after wheel');
  if (kind === 'body') {
    const destinationY = now.scroll;
    await page.keyboard.press('Tab');
    now = await reading(page);
    assert.equal(now.focus, 'turnlink-1-divider');
    assert(now.scroll < destinationY, 'Tab must reveal the original reply time');
    await button.click();
    await page.keyboard.press('Shift+Tab');
    now = await reading(page);
    assert.equal(now.focus, 'answer:turnlink-1');
    assert(now.scroll < destinationY, 'Shift+Tab must reveal the original answer');
  }
}

async function measure(page, source) {
  await seed(page, source);
  return page.evaluate(async () => {
    const reader = $('reader'), before = performance.memory?.usedJSHeapSize;
    const button = document.querySelector('#turnlink-1 [data-open-turn]');
    button.focus({ preventScroll: true });
    const start = performance.now();
    button.click();
    document.querySelector('#turnlink-3-question').getBoundingClientRect();
    const dispatchMs = performance.now() - start;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    const visibleControls = [...reader.querySelectorAll('button,[role="button"],[role="link"]')].filter(control => {
      const r = control.getBoundingClientRect(), clip = reader.getBoundingClientRect();
      return r.width > 0 && r.height > 0 && r.bottom > clip.top && r.top < clip.bottom;
    }).length;
    return { dispatchMs, settledMs: performance.now() - start, visibleControls,
      heapBytes: before == null ? null : performance.memory.usedJSHeapSize - before };
  });
}

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH,
    args: ['--enable-precise-memory-info'] });
  try {
    const url = pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1';
    const baseline = process.env.TEXEED_TURN_LINK_BASELINE;
    if (baseline) {
      const pages = { before: await browser.newPage({ viewport: { width: 876, height: 740 } }),
        candidate: await browser.newPage({ viewport: { width: 876, height: 740 } }) };
      await pages.before.goto(pathToFileURL(path.resolve(baseline)).href + '?test=1');
      await pages.candidate.goto(url);
      const pairs = [];
      for (let i = 0; i <= 7; ++i) {
        const pair = {};
        for (const label of (i % 2 ? ['candidate', 'before'] : ['before', 'candidate'])) {
          pair[label] = { body: await measure(pages[label], 'body'), table: await measure(pages[label], 'table') };
        }
        if (i) pairs.push(pair);
      }
      if (process.env.TEXEED_TURN_LINK_REPORT) fs.writeFileSync(process.env.TEXEED_TURN_LINK_REPORT, JSON.stringify({ pairs }, null, 2) + '\n');
    } else {
      for (const width of [876, 520]) {
        const page = await browser.newPage({ viewport: { width, height: 740 } });
        const errors = [];
        page.on('pageerror', e => errors.push(e.message));
        await page.goto(url);
        for (const source of ['body', 'table']) await verify(page, source);
        assert.deepEqual(errors, []);
        await page.close();
      }
      console.log('PASS: inline jump buttons in prose and table cells, focus across rerender, keyboard, wheel, and neighboring fold state');
    }
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
