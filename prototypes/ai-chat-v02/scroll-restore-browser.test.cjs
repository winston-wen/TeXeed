'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try { ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright')); }
catch (error) {
  if (process.env.CI || process.env.TEXEED_PLAYWRIGHT_PATH) throw error;
  console.log('SKIP scroll restore: Playwright unavailable'); process.exit(0);
}

(async () => {
  const browser = await chromium.launch({ headless: true, ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const page = await browser.newPage({ viewport: { width: 849, height: 932 } });
    const errors = []; page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(process.env.TEXEED_PROTOTYPE||__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => document.fonts.ready);
    await page.waitForTimeout(350);
    const reader = page.locator('#reader');
    await page.locator('#composer').fill('保留草稿');
    await reader.evaluate(el => { el.scrollTop = el.scrollHeight; });
    await page.waitForTimeout(250);
    const bottom = await reader.evaluate(el => el.scrollTop);
    assert(bottom > 500, 'fixture must contain scrollable reading content');
    await page.evaluate(() => {
      const nativeFrame = window.requestAnimationFrame;
      window.__pendingRestoreFrames = [];
      window.requestAnimationFrame = callback => { window.__pendingRestoreFrames.push(callback); return 1; };
      try { renderConversation(); } finally { window.requestAnimationFrame = nativeFrame; }
    });
    const box = await reader.boundingBox();
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    await page.mouse.wheel(0, -350);
    await page.waitForTimeout(180);
    const afterWheel = await reader.evaluate(el => el.scrollTop);
    assert(afterWheel < bottom - 100, 'wheel must move the reading viewport upward');
    await page.evaluate(() => { for (const callback of window.__pendingRestoreFrames.splice(0)) callback(performance.now()); });
    await page.waitForTimeout(350);
    const afterRestore = await reader.evaluate(el => el.scrollTop);
    assert(Math.abs(afterRestore - afterWheel) < 3, `late restore overrode wheel: ${afterWheel} -> ${afterRestore}`);
    if (process.env.TEXEED_SCREENSHOT_PATH) await page.screenshot({ path: process.env.TEXEED_SCREENSHOT_PATH });
    await page.reload(); await page.waitForTimeout(500);
    assert(Math.abs((await reader.evaluate(el => el.scrollTop)) - afterWheel) < 5, 'reopening must restore the user viewport');
    assert.equal(await page.locator('#composer').inputValue(), '保留草稿');
    await page.evaluate(() => { current().entries.forEach(entry => entry.selected = false); renderEntries(); });
    await page.evaluate(() => {
      window.shortPlayback = DATA.playback.answerHtml;
      DATA.playback.answerHtml += '<p>长回答里的后续段落。</p>'.repeat(70);
    });
    await page.locator('#send').click();
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    await page.mouse.wheel(0, -350); await page.waitForTimeout(250);
    const during = await reader.evaluate(el => el.scrollTop);
    await page.waitForTimeout(2000);
    const start = await reader.evaluate(el => {
      const divider = [...el.querySelectorAll('.answer-start-divider')].at(-1);
      const number = divider.querySelector('.turn-number').getBoundingClientRect();
      const top = el.getBoundingClientRect().top;
      DATA.playback.answerHtml = window.shortPlayback;
      return { rule: divider.getBoundingClientRect().top - top, center: (number.top + number.bottom) / 2 - top,
        offset: el.scrollTop, remaining: el.scrollHeight - el.clientHeight - el.scrollTop };
    });
    assert(start.offset > during && start.remaining > 500, 'long answer must move to its start, away from the end');
    assert(start.rule >= 12 && start.rule < 20 && Math.abs(start.center - start.rule) < 1, JSON.stringify(start));
    await page.mouse.wheel(0, 350); await page.waitForTimeout(300);
    assert((await reader.evaluate(el => el.scrollTop)) > start.offset + 100, 'completion must release the reader to subsequent wheel input');
    await page.locator('#composer').fill('继续提问'); await page.locator('#send').click();
    await page.waitForTimeout(2000);
    const distanceToBottom = await reader.evaluate(el => el.scrollHeight - el.clientHeight - el.scrollTop);
    assert(distanceToBottom < 5, 'a short answer should remain fully visible at the bottom');
    await require('./fold-boundary-wheel-browser.cjs')(page);
    assert.deepEqual(errors, []);
    console.log('PASS: wheel cancels delayed restore; reopen keeps viewport and draft; long answers open on the numbered rule and release scrolling, short answers fit');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
