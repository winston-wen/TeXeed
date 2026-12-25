'use strict';
const assert = require('node:assert/strict');
const { resolve } = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
  try {
    const page = await browser.newPage();
    await page.goto(pathToFileURL(resolve(__dirname, 'index.html')).href + '?test=1');
    const ids = await page.evaluate(() => {
      const first = current();
      first.draft = '第一份未发送草稿';
      const second = { id: 'keyboard-cycle-fixture', title: '切换夹具', draft: '第二份未发送草稿',
        entries: [], turns: [], permission: '完全访问' };
      state.conversations.push(second);
      openConversation(second.id);
      openConversation(first.id);
      return [first.id, second.id];
    });
    const selection = () => page.evaluate(() => ({
      tab: activeView, focus: document.activeElement.id, draft: document.getElementById('composer').value
    }));
    await page.locator('#composer').focus();
    await page.keyboard.press('Control+Tab');
    assert.deepEqual(await selection(), { tab: ids[1], focus: 'composer', draft: '第二份未发送草稿' });
    await page.keyboard.press('Control+Shift+Tab');
    assert.deepEqual(await selection(), { tab: ids[0], focus: 'composer', draft: '第一份未发送草稿' });
    console.log('PASS keyboard focus and both composer drafts survive same-pane tab cycling.');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
