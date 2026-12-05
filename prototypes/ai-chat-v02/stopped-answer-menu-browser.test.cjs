'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 980, height: 780 } });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => {
      current().draft = '保留这份主草稿';
      current().entries = [];
      current().bookmarks = [];
      state.reviewPinnedTurns = [];
      state.reviewTemporaryTurns = [];
      current().turns = [
        { id: 'stopped', question: '给出可供选择的段落。', answer: '先给中止内容，选这几个字。', incomplete: true,
          endReason: 'user', endedAt: '2026-12-06T01:00:00Z', segments: [] },
        { id: 'program', question: '早前失败的回复', answer: '程序中止旧稿仍在。', incomplete: true,
          endReason: 'program', endedAt: '2026-12-06T01:00:00Z', segments: [] },
        { id: 'dangling', question: '还没保存结束状态', answer: '尚无结束时间的草稿片段。', incomplete: true,
          endReason: 'program', segments: [] }
      ];
      renderConversation();
      persist();
    });
    async function context(turn, quote) {
      await page.evaluate(() => closePopups());
      const paragraph = page.locator('#' + turn + ' .answer p').first();
      await paragraph.scrollIntoViewIfNeeded();
      const point = await paragraph.evaluate((node, quote) => {
        const start = node.textContent.indexOf(quote);
        const range = document.createRange();
        range.setStart(node.firstChild, start);
        range.setEnd(node.firstChild, start + quote.length);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
        const { x, y, width, height } = range.getBoundingClientRect();
        return { x: x + width / 2, y: y + height / 2 };
      }, quote);
      await page.mouse.click(point.x, point.y, { button: 'right' });
      assert.equal(await page.locator('#answer-menu').isVisible(), true);
    }
    const annotation = page.locator('#annotate'), branch = page.locator('#branch-conversation');
    const bookmark = page.locator('#bookmark-selection');
    await context('program', '程序中止旧稿');
    assert.ok(await annotation.isEnabled() && await bookmark.isEnabled() && await branch.isEnabled());
    await context('dangling', '草稿片段');
    assert.deepEqual(await page.evaluate(() => ({
      annotation: $('annotate').disabled, bookmark: $('bookmark-selection').disabled,
      branch: $('branch-conversation').disabled, target: context?.turn,
      eligible: canReferenceTurn(current().turns.at(-1))
    })), { annotation: true, bookmark: true, branch: true, target: 'dangling', eligible: false });
    assert.equal(await page.locator('#copy-selection').isEnabled(), true);

    await page.evaluate(() => {
      running = { turn: current().turns[0], selected: [], timers: [] };
      renderTurns();
    });
    await context('stopped', '中止内容');
    assert.ok(await annotation.isDisabled() && await bookmark.isDisabled() && await branch.isDisabled());
    await page.evaluate(() => { running = null; renderTurns(); });

    await context('stopped', '中止内容');
    assert.ok(await annotation.isEnabled() && await bookmark.isEnabled() && await branch.isEnabled());
    for (const id of ['revise-here', 'revision-ai', 'revision-history']) {
      assert.equal(await page.locator('#' + id).isVisible(), false);
    }
    await annotation.click();
    await page.locator('#annotation-input').fill('中止后看这一句');
    await page.locator('#send-annotation').click();
    assert.equal(await page.evaluate(() => current().entries[0].quote), '中止内容');
    await context('stopped', '中止内容');
    await bookmark.click();
    await page.locator('#bookmark-name').fill('中止标签');
    await page.locator('#bookmark-save').click();
    assert.equal(await page.evaluate(() => current().bookmarks[0].quote), '中止内容');
    await context('stopped', '中止内容');
    await branch.click();
    assert.equal(await page.evaluate(() => current().branchSource.quote), '中止内容');
    await page.locator('#branch-origin-return').click();
    assert.equal(await page.locator('#composer').inputValue(), '保留这份主草稿');
    assert.deepEqual(errors, []);
    console.log('PASS stopped-answer sources, unfinalized guard and branch return');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
