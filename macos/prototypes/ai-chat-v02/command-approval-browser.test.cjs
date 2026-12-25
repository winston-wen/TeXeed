'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch({headless:true});
 try{
  const page=await browser.newPage({viewport:{width:1250,height:900}});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
   const c=current();c.turns=[];c.entries=[];c.draft='';c.permission='执行前询问';renderConversation();persist();
  });
  await page.keyboard.press('Control+Alt+t');
  await page.locator('#playback-mode').selectOption('command-approval');
  await page.locator('#close-lab').click();
  const prompt=page.getByRole('dialog',{name:'允许执行此命令？'});
  async function send(label){
   await page.locator('#composer').fill(label);
   await page.locator('#send').click();
  }
  await send('先校验复测');await prompt.waitFor();
  assert.equal(await prompt.locator('details[open]').count(),0);
  const disclosure=prompt.getByText('查看命令全文',{exact:true});
  await disclosure.click();
  assert.match(await prompt.locator('pre').innerText(),/Write-Output '本机合成夹具'/);
  assert.equal(await prompt.locator('pre .revision-approval-code-line').count(),1);
  await prompt.getByRole('button',{name:'其他意见'}).click();
  const input=prompt.getByRole('textbox',{name:'其他意见'});
  assert(await input.evaluate(el=>el===document.activeElement));
  await page.keyboard.press('Control+Enter');assert(await prompt.isVisible());
  await input.fill('只读核对');await page.keyboard.press('Enter');await page.keyboard.insertText('不要改文件');
  const initial=await page.evaluate(()=>current().turns[0].id);
  await page.keyboard.press('Control+Enter');
  await prompt.waitFor({state:'detached'});
  const first=await page.evaluate(()=>current().turns[0]);
  assert(first.answeredAt&&first.id===initial);assert.match(first.answer,/只读核对\n不要改文件[\s\S]*不是批准/);
  await send('现在允许类似');await prompt.waitFor();
  await prompt.getByRole('button',{name:'允许类似'}).click();
  await prompt.waitFor({state:'detached'});
  await send('同一会话再回放');await page.waitForFunction(()=>current().turns[2]?.answeredAt);
  assert.equal(await prompt.count(),0);assert.match(await page.evaluate(()=>current().turns[2].answer),/没有执行任何真实程序/);
  await page.evaluate(()=>{current().permission='只读';persist();});
  await send('只读模式不弹命令窗口');
  await page.waitForFunction(()=>current().turns[3]?.answeredAt);
  assert.equal(await prompt.count(),0);assert.match(await page.evaluate(()=>current().turns[3].answer),/只读，未执行命令/);
  console.log('PASS: displayed Shell approval, retained multiline feedback, session grant and read-only playback');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
