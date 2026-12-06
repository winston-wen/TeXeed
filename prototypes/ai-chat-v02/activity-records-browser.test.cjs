'use strict';
const assert = require('node:assert/strict');
const { resolve } = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true, ...(process.env.TEXEED_BROWSER_PATH
    ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const page = await browser.newPage({ viewport: { width: 840, height: 760 } });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(resolve(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => {
      const c = current();
      const answer = ['最后的公式正文。', '`main.tex` 已保存。**目前已有修改。 **对应行号：', '', '| 位置 | 备注 |',
        '| --- | --- |', '| `main.tex:17` | **表格强调** |', '', '```tex', '\\LaTeX', '```'].join('\n');
      c.turns = [{ id: 'process-fixture', question: '检查排版', sentAt: '2026-12-05T23:59:55+08:00',
        answeredAt: '2026-12-06T00:00:18+08:00', answer, segments: [
          { id: 'read', kind: 'activity', text: '已读取源码 · main.tex', details: 'main.tex:1\n\\documentclass{article}', time: '2026-12-05T23:59:55+08:00' },
          { id: 'request-state-2', kind: 'activity', text: '已连接 AI' },
          { id: 'compile', kind: 'activity', text: '编译成功', details: '编译成功', time: '2026-12-06T00:00:01+08:00' },
          { id: 'final', kind: 'final', text: answer },
          { id: 'check', kind: 'activity', text: '公式排版检查通过', time: '2026-12-06T01:00:16+09:00' },
        ] }];
      c.draft = '尚未发送的问题';
      renderConversation();
    });
    const turn = page.locator('#process-fixture');
    const records = turn.locator('details.activity');
    assert.deepEqual(await records.locator('summary').allTextContents(),
      ['已读取源码 · main.tex', '编译成功', '公式排版检查通过']);
    assert.equal(await turn.locator('.after-answer summary').textContent(), '公式排版检查通过');
    assert.equal(await records.locator('textarea').count(), 0, 'collapsed details should be lazy');
    const first = records.first().locator('summary');
    const before = await first.boundingBox();
    const answer = turn.locator('.answer');
    const origin = await answer.locator('p').first().boundingBox();
    assert.ok(Math.abs(before.x - origin.x) < 2, 'the process caption and the answer did not share a left edge');
    assert.equal(await first.evaluate(node => getComputedStyle(node).textDecorationLine), 'none');
    assert.equal(await answer.locator('td code').textContent(), 'main.tex:17');
    assert.equal(await answer.locator('td strong').textContent(), '表格强调');
    assert.equal((await answer.locator('p strong').textContent()).trim(), '目前已有修改。');
    assert.equal((await answer.locator('pre code').textContent()).trim(), '\\LaTeX');
    await first.click();
    const editor = records.first().locator('textarea');
    await editor.waitFor();
    assert.equal(await editor.inputValue(), 'main.tex:1\n\\documentclass{article}');
    assert.equal(await records.first().locator('time').textContent(), '23:59:55');
    assert.ok(Math.abs((await first.boundingBox()).y - before.y) < 2, 'opening detail moved the caption');
    await page.evaluate(() => {
      current().turns[0].segments[0].details = '更新后的实际过程\n仍保留时间';
      renderTurns();
    });
    await editor.waitFor();
    assert.equal(await editor.inputValue(), '更新后的实际过程\n仍保留时间');
    await first.click();
    await editor.waitFor({ state: 'hidden' });
    await records.nth(1).locator('summary').click();
    assert.equal(await records.nth(1).locator('time').textContent(), '+1d 00:00:01');
    assert.equal(await records.nth(1).locator('textarea').count(), 0);
    await records.nth(2).locator('summary').click();
    assert.equal(await records.nth(2).locator('time').textContent(), '2026-12-06 (+9) 01:00:16');
    assert.equal(await page.locator('#composer').inputValue(), '尚未发送的问题');
    assert.deepEqual(errors, []);
    console.log('PASS ordered process records, lazy detail, unchanged caption, live detail update, and precise timestamps.');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
