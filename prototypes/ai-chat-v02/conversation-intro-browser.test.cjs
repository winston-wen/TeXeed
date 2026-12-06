'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
(async()=>{
 const browser=await chromium.launch({headless:true,ignoreDefaultArgs:['--hide-scrollbars'],executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const page=await browser.newPage({viewport:{width:876,height:809}});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   const empty={id:'empty-intro',title:'新对话',draft:'保留空会话草稿',turns:[],entries:[]};
   const parent={id:'origin-parent',title:'上游',draft:'上游原草稿',entries:[],turns:[{id:'origin-turn',question:'来一段说明',
     answer:('前文。\n\n').repeat(14)+'青岚文本锚点用于新开追问。\n\n'+('之后的段落。\n\n').repeat(22)}]};
   state.conversations=[empty,parent];openTabs=[];openConversation(empty.id);
  });
  function close(a,b){return a.length===b.length&&a.every((n,i)=>Math.abs(n-b[i])<.1);}
  async function box(selector) {
   return page.locator(selector).evaluate(node=>{
    const r=node.getBoundingClientRect(),pane=document.querySelector('#chat').getBoundingClientRect();
    return [r.x-pane.x,r.y-pane.y,r.width,r.height];
   });
  }
  const emptyWide=await box('.empty');
  assert.ok(close(emptyWide,[32,84.29,796,108.50]),JSON.stringify(emptyWide));
  const hints=await box('.empty p:last-child');
  assert.equal(hints[0],250);
  assert.equal(hints[2],360);
  const composer=page.locator('#composer'),draft='保留空会话草稿';
  assert.equal(await composer.inputValue(),draft);
  await page.setViewportSize({width:520,height:809});
  const emptyNarrow=await box('.empty');
  assert.ok(close(emptyNarrow,[32,84.29,440,108.50]),JSON.stringify(emptyNarrow));
  assert.equal(await composer.inputValue(),draft);
  await page.setViewportSize({width:876,height:809});
  await page.evaluate(()=>openConversation('origin-parent'));
  const quote=page.locator('.passage').filter({hasText:'青岚文本锚点用于新开追问。'}).first();
  await quote.scrollIntoViewIfNeeded();
  await quote.evaluate(el=>{
    const r=document.createRange();r.selectNodeContents(el);getSelection().removeAllRanges();getSelection().addRange(r);
  });
  await quote.click({button:'right'});await page.locator('#branch-conversation').click();
  const branch=await page.evaluate(()=>current().id);
  assert.equal(await page.evaluate(()=>document.activeElement.tagName),'MAIN');
  assert.equal(await page.locator('[role=tab]').count(),3);
  const header=await box('.branch-origin-header'),button=await box('#branch-origin-return');
  assert.ok(close(header,[32,51.29,796,22.9]),JSON.stringify(header));
  assert.ok(close(button,[759,51.29,66,22.9]),JSON.stringify(button));
  await page.locator('.branch-origin-header span').click();
  const body=page.locator('.branch-origin-view > .rich-text');
  assert.match(await body.textContent(),/青岚文本锚点用于新开追问/);
  await body.dblclick();
  assert.equal(await page.evaluate(()=>current().id),branch,'preview and caption must not navigate');
  await page.locator('#entries-button').click();
  assert.equal(await page.locator('#entries .entry-remove').getAttribute('title'),'追问出处暂不可删除');
  assert.equal(await page.locator('#entries .entry-remove').isDisabled(),true);
  const check=page.locator('#entries [type=checkbox]');
  assert.equal(await check.isChecked(),true);
  await check.uncheck();assert.equal(await page.evaluate(()=>current().entries[0].selected),false);
  assert.equal(await page.locator('#entries .entry').count(),1);
  await check.check();assert.equal(await page.evaluate(()=>current().entries[0].selected),true);
  await page.keyboard.press('Escape');
  await composer.fill('追问草稿');
  await page.locator('#branch-origin-return').click();
  assert.equal(await page.evaluate(()=>current().id),'origin-parent');
  assert.equal(await page.evaluate(()=>document.activeElement.tagName),'MAIN');
  assert.equal(await composer.inputValue(),'上游原草稿');
  await page.locator('[role=tab][data-tab="'+branch+'"]').click();
  assert.equal(await composer.inputValue(),'追问草稿');
  await page.setViewportSize({width:520,height:809});
  const narrowButton=await box('#branch-origin-return');
  assert.ok(close(narrowButton,[403,51.29,66,22.9]),JSON.stringify(narrowButton));
  assert.equal(await page.locator('#entries-button').textContent(),'引用 · 1');
  await page.reload();
  assert.equal(await composer.inputValue(),'追问草稿');
  assert.equal(await page.evaluate(()=>state.conversations.find(x=>x.id==='empty-intro').draft),draft);
  console.log(JSON.stringify({emptyWide,emptyNarrow,header,button,narrowButton,protectedReference:true,focus:'MAIN'}));
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
