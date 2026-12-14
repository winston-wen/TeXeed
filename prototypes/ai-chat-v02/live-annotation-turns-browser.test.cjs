'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({headless: true, executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const page = await browser.newPage({viewport: {width: 1000, height: 800}});
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => {
      const c = current();
      state.reviewPinnedTurns = []; state.reviewTemporaryTurns = []; state.reviewAutoSeen = {};
      c.turns = []; c.entries = []; c.draft = '';
      renderConversation();
    });
    const questions = ['请标出 shape 和 dtype', '请检查 255 次多项式', '请解释系数的范围'];
    const batches = [[questions[0]], [questions[1]], [questions[2]], [questions[2]],
      questions.slice(0, 2), [questions[1], questions[0]], [], questions];
    for (const [index, batch] of batches.entries()) {
      if (index !== 3) {
        await page.evaluate(batch => {
          const c = current();
          for (const question of batch) c.entries.push({id: crypto.randomUUID(), number: c.next++, title: '源码批注',
            selected: true, question, sources: [{file:'main.tex', text:'所选原文'}], pdf: []});
          renderEntries();
        }, batch);
        if (!batch.length) await page.locator('#composer').fill('纯文字问题');
        await page.locator('#send').click();
      } else {
        const retry = page.locator('[data-retry-turn]');
        await retry.focus();
        await page.keyboard.down('Space');
        await page.keyboard.down('Space');
        await page.keyboard.up('Space');
        assert.equal(await page.evaluate(() => Boolean(running)), false);
        assert.equal(await retry.isVisible(), true);
        await retry.click();
      }
      const summary = page.locator('.turn').last().locator('.sent-summary');
      assert.equal(await page.locator('#stop').isVisible(), true,
        'Expected an active reply on turn ' + (index + 1) + ': ' + errors.join(', ') + ' ' + await page.locator('#status').innerText());
      const labels = batch.map((question, j) => (j + 1) + '. ' + question);
      assert.deepEqual(await summary.allInnerTexts(), labels);
      assert.deepEqual(await page.evaluate(() => current().turns.at(-1).request.annotations.map(e=>e.question)), batch);
      if (index === 1 && process.env.TEXEED_ANNOTATION_TURN_SCREENSHOT)
        await page.screenshot({path:process.env.TEXEED_ANNOTATION_TURN_SCREENSHOT});
      if (index === 2) await page.locator('#stop').click();
      await page.waitForFunction(() => !running);
      assert.deepEqual(await summary.allInnerTexts(), labels);
      assert.equal(await page.evaluate(() => current().turns.at(-1).endReason === 'user'), index === 2);
    }
    await page.evaluate(() => {
      const c=current();
      c.entries.push({id:crypto.randomUUID(),number:c.next++,title:'源码批注',selected:false,question:'',sources:[{file:'main.tex', text:'% TODO 核对下标'}],pdf:[]});
      renderEntries();
    });
    const initial=await page.evaluate(()=>current().turns.length);
    await page.locator('#send').click();
    assert.equal(await page.evaluate(()=>current().turns.length),initial);
    await page.evaluate(()=>{current().entries[0].selected=true;renderEntries();});
    await page.locator('#composer').press('Control+Enter');
    await page.waitForFunction(()=>!!running);
    assert.match(await page.locator('.turn').last().locator('.sent-summary').innerText(),/TODO 核对下标/);
    await page.waitForFunction(()=>!running);
    if (process.env.TEXEED_TODO_SCREENSHOT) await page.screenshot({path:process.env.TEXEED_TODO_SCREENSHOT});
    await page.reload();
    const sent=await page.evaluate(()=>current().turns.at(-1).request);
    assert.equal(sent.prompt,'');
    assert.equal(sent.annotations[0].question,'');
    assert.equal(sent.annotations[0].sources[0].text,'% TODO 核对下标');
    console.log('PASS: live and saved annotation on natural completion, stop and retry');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
