'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async()=>{
  const browser = await chromium.launch({executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const page=await browser.newPage();
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
    await page.evaluate(()=>localStorage.setItem(KEY+'-workspaces',JSON.stringify({connections:[],activeId:null})));
    await page.reload();
    await page.evaluate(()=>newConversation());
    assert.equal(await page.locator('#model option').count(),0);
    assert.deepEqual(await page.locator('#effort option').allTextContents(),['服务端默认']);
    for(const id of ['model','effort']){
      await page.locator('#'+id).click();
      const list=page.locator('#composer-choice-list');
      assert.equal(await list.locator('[role=option]').count(),id==='model'?0:1);
      if(id==='model')assert.equal((await list.boundingBox()).height,2);
      await page.keyboard.press('Escape');
      assert.equal(await page.evaluate(()=>document.activeElement.id),id);
    }
    await page.locator('#send').click();
    assert.equal(await page.locator('#status').textContent(),'请输入问题，或选择要发送的标注。');
    const draft='一\n二\n三\n四\n五';
    await page.locator('#composer').fill(draft);
    await page.keyboard.press('Control+Enter');
    assert.equal(await page.locator('#status').textContent(),'请在 AI 设置中激活已配置的连接。');
    assert.equal(await page.evaluate(()=>document.activeElement.id),'composer');
    assert.equal(await page.evaluate(()=>current().turns.length),0);
    await page.reload();
    assert.equal(await page.locator('#composer').inputValue(),draft);
    assert.deepEqual(errors,[]);
    console.log('PASS disconnected model, effort, empty send and retained draft');
  } finally {await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
