'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({headless:true, executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const page = await browser.newPage({viewport:{width:420,height:780}});
    const errors = [];
    page.on('pageerror', e => errors.push(e.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => newConversation());
    const mode = async value => {
      await page.keyboard.press('Control+Alt+t');
      await page.locator('#playback-mode').selectOption(value);
      await page.locator('#close-lab').click();
    };
    await mode('decision');
    await page.locator('#composer').fill('解释正方形周长');
    await page.locator('#send').click();
    const turn = page.locator('#thread article.turn');
    await turn.getByLabel('先看例子').check();
    await mode('compression');
    await page.locator('#composer').fill('留给下一轮');
    await turn.getByRole('button',{name:'确认并继续',exact:true}).click();
    const lamp = turn.locator('.thinking-dot');
    const original = await lamp.elementHandle();
    for (const text of ['已完成 0/3','网络连接中断','已完成 1/3','等待 AI 响应']) {
      await turn.locator('.pending-label-text').filter({hasText:text}).waitFor({timeout:6500});
      const box = await original.evaluate(dot => {
        const rect = dot.getBoundingClientRect(), row = dot.closest('.answer-time').getBoundingClientRect();
        return [dot.isConnected,rect.width,row.height,rect.top-row.top,document.activeElement.className];
      });
      assert.deepEqual(box.slice(0,2),[true,13]);
      assert.equal(box[2],text==='网络连接中断'?53:26.5);
      assert.ok(Math.abs(box[3]-box[2]+17)<1);
      assert.match(box[4],/\bapp\b/);
    }
    await page.waitForFunction(() => !running);
    await page.reload();
    assert.equal(await turn.count(),1);
    assert.match(await turn.innerText(),/4 × 3 = 12/);
    assert.equal(await lamp.count(),0);
    assert.equal(await page.locator('#composer').inputValue(),'留给下一轮');
    assert.doesNotMatch(await page.evaluate(()=>JSON.stringify(current().turns)),/正在压缩|网络连接中断/);
    assert.deepEqual(errors,[]);
  } finally { await browser.close(); }
})().catch(error => {console.error(error); process.exitCode=1;});
