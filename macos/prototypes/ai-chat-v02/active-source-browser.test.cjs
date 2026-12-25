'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    for (const name of ['index', 'branching']) {
      const page = await browser.newPage({viewport: {width: 960, height: 740}});
      await page.goto(pathToFileURL(path.join(__dirname, name + '.html')).href + '?test=1');
      if (name === 'index') await page.evaluate(() => newConversation());
      const chip = page.locator('#active-source');
      const pick = path => page.evaluate(value => {
        const picker = document.getElementById('source-picker');
        picker.value = value;
        picker.dispatchEvent(new Event('change'));
      }, path);
      assert.equal(await chip.locator('span').textContent(), 'main.tex');
      await page.locator('#composer').fill('请解释这个文件');
      await chip.click({timeout: 4000});
      assert.equal(await chip.locator('span').textContent(), '当前文件');
      await pick('');
      assert(!await chip.isVisible());
      await pick('qa.md');
      assert.equal(await chip.locator('span').textContent(), 'qa.md');
      assert.equal(await page.locator('#composer').inputValue(), '请解释这个文件');
      if (process.env.TEXEED_SOURCE_SCREENSHOT)
        await page.locator('.composer-references').screenshot({path: process.env.TEXEED_SOURCE_SCREENSHOT + name + '.png'});
      if (name === 'index') {
        await page.evaluate(() => { send(); });
        await pick('main.tex');
        assert.equal(await page.evaluate(() => current().turns.at(-1).request.activeSource), 'qa.md');
      } else {
        await page.locator('#demo-running').click({timeout: 4000});
        await page.locator('#enqueue').click({timeout: 4000});
        await pick('main.tex');
        assert.equal(await page.evaluate(() => {
          const state = branchDemo.getState();
          return state.followups[state.active][0].activeSource;
        }), 'qa.md');
      }
      await page.close();
    }
    console.log('PASS: active file changes, exclusion, drafts and submission snapshots');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
