'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({headless:true, executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const page = await browser.newPage({viewport:{width:560,height:780}});
    const errors = [];
    page.on('pageerror', e => errors.push(e.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => newConversation());
    await page.keyboard.press('Control+Alt+t');
    await page.locator('#playback-mode').selectOption('compression');
    await page.locator('#close-lab').click();
    await page.locator('#composer').fill('继续上次的推导，保留我给出的约束。');
    await page.locator('#send').click();
    const footer = page.locator('.turn').last().locator('.thinking-label');
    const status = footer.locator('.pending-label-text');
    const lamp = await footer.locator('.thinking-dot').elementHandle();
    for (const phase of ['正在压缩工作上下文（已完成 0/3）','正在压缩工作上下文（已完成 1/3）',
                         '正在压缩工作上下文（已完成 2/3）','正在合并分段摘要（1/1）']) {
      await status.getByText(phase, {exact:true}).waitFor({timeout:5000});
      assert.ok(await lamp.evaluate(node => node.isConnected && node.getBoundingClientRect().width === 13));
      assert.equal(await page.locator('.turn .activity').count(), 0);
      if (phase.includes('1/3') && process.env.TEXEED_COMPRESSION_SCREENSHOT)
        await page.screenshot({path:process.env.TEXEED_COMPRESSION_SCREENSHOT});
    }
    await status.getByText('等待 AI 响应',{exact:true}).waitFor({timeout:5000});
    await page.waitForFunction(() => !running);
    assert.equal(await page.getByText('已压缩工作上下文 · 继续当前任务', {exact:true}).count(), 1);
    await page.locator('#composer').fill('继续检查引用。');
    await page.locator('#send').click();
    await page.locator('#composer').fill('保留我的草稿。');
    await page.locator('#stop').click();
    await page.reload();
    assert.equal(await page.locator('#composer').inputValue(), '保留我的草稿。');
    assert.equal(await page.locator('.thinking-label').count(), 0);
    assert.equal(await page.getByText('已压缩工作上下文 · 继续当前任务', {exact:true}).count(), 1);
    assert.doesNotMatch(await page.evaluate(() => JSON.stringify(current().turns)), /正在压缩|正在合并分段/);
    assert.deepEqual(errors, []);
    console.log('PASS: compression playback updates one footer, clears on stop, and retains the draft after reload.');
  } finally { await browser.close(); }
})().catch(error => {console.error(error); process.exitCode=1;});
