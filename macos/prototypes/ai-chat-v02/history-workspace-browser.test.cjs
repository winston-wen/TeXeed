'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const ref=require('../../tests/performance-baselines/macos-ai-history-workspace-20261207/kuma.json');
const fixture=require('../../tests/TeXeed.Mac.Tests/ai_history_workspace_native/fixture.json');
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
const record=(c)=>({id:c.Id,title:c.Title,draft:c.Draft,updatedAt:c.UpdatedAt,next:2,entries:[],turns:c.Turns.map(t=>({
  id:t.Id,question:t.Question,answer:t.Answer,sentAt:t.SentAt,answeredAt:t.AnsweredAt}))});
const check=(page,id)=>page.locator('#history [data-id="'+id+'"] input[type=checkbox]');
const title=(page,id)=>page.locator('#history [data-id="'+id+'"] .history-title');
const search=page=>page.locator('#history-search');
const waitCount=(page,n)=>page.waitForFunction(n=>document.querySelector('#history-count').textContent.endsWith('、'+n+' 条'),n);
const waitSelected=(page,n)=>page.waitForFunction(n=>document.querySelector('#history-selected').textContent==='已选中 '+n+' 条',n);
const focused=page=>page.evaluate(()=>document.activeElement.getAttribute('aria-label')||document.activeElement.textContent.trim().slice(0,35));
async function prepare(page,theme) {
  await page.evaluate(({data,theme})=>{
    document.documentElement.dataset.theme=theme;
    state.conversations=data;state.active='fixture-0';openTabs=['fixture-0'];showView('fixture-0');
  },{data:fixture.map(record),theme});
}
async function frames(page){
 return page.evaluate(()=>{
  const host=document.querySelector('#history'),b=host.getBoundingClientRect(),q=s=>host.querySelector(s);
  const get=(s)=>{
    const el=q(s);if(!el)return [];
    const r=el.getBoundingClientRect();return [r.left-b.left,r.top-b.top,r.width,r.height];
  };
  const selectors={search:'#history-search','搜索历史对话':'#history-search-button','刷新':'#history-refresh','全选':'#history-all',
    '取消选择':'#history-clear','删除所选':'#history-delete',selected:'#history-selected',hint:'.history-hint',list:'#history-viewport',
    checkbox:'[data-id="fixture-0"] input',title:'[data-id="fixture-0"] .history-title',openBadge:'.history-open-status',
    '历史页码':'#history-page',count:'#history-count','跳转页码':'#history-go','上一页':'#history-prev','下一页':'#history-next',
    rename:'.history-title-editor',submit:'.history-accept',empty:'.history-empty'};
  return Object.fromEntries(Object.entries(selectors).map(([key,s])=>[key,get(s)]));
 });
}
const close=(a,b,name,d=.12)=>assert(a.length===4&&a.every((v,i)=>Math.abs(v-b[i])<d),name+': '+a+' versus '+b);
async function verify(browser,width,theme) {
  const page=await browser.newPage({viewport:{width,height:777}});
  const errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.goto(url);await prepare(page,theme);
  await page.locator('#ai-menu-button').click();await page.locator('#ai-recent').click();
  await page.getByRole('menuitem',{name:'管理 AI 会话历史'}).click();
  await waitCount(page,20);
  const geometry=await frames(page), entry=await focused(page);
  assert.equal(entry,'搜索 AI 历史对话');
  const tab=[];
  for(let i=0;i<7;i++){await page.keyboard.press('Tab');tab.push((await focused(page)).replace(/^打开对话：/,''));}
  assert.deepEqual(tab,ref.tabFromSearch);
  const pageBox=page.locator('#history-page');
  await page.locator('#history-go').focus();
  await page.keyboard.press('Tab');
  assert.deepEqual(await pageBox.evaluate(e=>[e.selectionStart,e.selectionEnd]),[0,0]);
  await page.keyboard.press('Tab');
  assert.equal(await focused(page),'搜索历史对话');
  await page.keyboard.press('Tab');
  assert.equal(await focused(page),'搜索 AI 历史对话');
  await pageBox.fill('2');await pageBox.press('Enter');
  assert.equal(await focused(page),'历史页码');
  assert.equal(await pageBox.inputValue(),'2');
  await pageBox.fill('1');await pageBox.press('Enter');
  const reverse=[];
  for(let i=0;i<2;i++){await page.keyboard.press('Shift+Tab');reverse.push(await focused(page));}
  assert.deepEqual(reverse,ref.backTabFromPage);
  assert.equal(await check(page,'fixture-0').isDisabled(),true);
  assert.equal(await page.locator('.history-row').count(),15);
  await title(page,'fixture-6').dblclick();
  const edit=page.getByRole('textbox',{name:'修改历史标题'});await edit.waitFor();
  await edit.evaluate(el=>{if(document.activeElement!==el||el.selectionStart!==0||el.selectionEnd!==el.value.length)throw Error('selection');});
  for(const field of [edit,search(page),pageBox]){
   assert.equal(await field.evaluate(el=>getComputedStyle(el).paddingLeft),'10px');
  }
  await page.keyboard.press('Tab');assert.equal(await focused(page),'提交标题');
  await page.keyboard.press('Shift+Tab');assert.equal(await focused(page),'修改历史标题');
  const during=await frames(page);geometry.rename=during.rename;geometry.submit=during.submit;
  await page.keyboard.press('Escape');
  const appFocused=()=>page.evaluate(()=>document.activeElement===document.querySelector('main.app'));
  assert(await appFocused());
  await title(page,'fixture-6').dblclick();await edit.fill('07 renamed fixture');await page.keyboard.press('Enter');
  assert(await appFocused());
  assert.equal(await title(page,'fixture-6').innerText(),'07 renamed fixture');
  await search(page).fill('needle42');await waitCount(page,4);
  await page.locator('#history-all').click();await waitSelected(page,3);
  await search(page).fill('draft-only');await waitCount(page,0);await waitSelected(page,3);
  geometry.empty=(await frames(page)).empty;
  await page.locator('#history-clear').click();await waitSelected(page,0);
  await search(page).fill('');await waitCount(page,20);
  await check(page,'fixture-1').check();
  await title(page,'fixture-2').click();
  await page.locator('#history-next').click();assert.equal(await page.locator('#history-page').inputValue(),'2');
  await page.waitForTimeout(550);
  assert.equal(await focused(page),'下一页');
  await check(page,'fixture-17').check();await waitSelected(page,2);
  for(let i=0;i<2;i++){
   await title(page,'fixture-17').dblclick();
   assert.equal(await edit.inputValue(),'18 普通合成会话');
   await edit.fill('临时修改');await edit.press('Escape');
   assert.equal(await check(page,'fixture-17').isChecked(),true);
  }
  await page.locator('#history-prev').click();assert.equal(await page.locator('#history-page').inputValue(),'1');
  assert.equal(await check(page,'fixture-1').isChecked(),true);
  await page.locator('#history-all').click();await waitSelected(page,19);
  await page.locator('#history-clear').click();await waitSelected(page,0);
  await check(page,'fixture-7').check();
  const deleteBox=await page.locator('#history-delete').boundingBox();
  await page.mouse.move(deleteBox.x+deleteBox.width/2,deleteBox.y+deleteBox.height/2);await page.mouse.down();
  await waitCount(page,20);await page.mouse.up();await waitCount(page,19);
  assert(await appFocused());
  assert.deepEqual(await page.evaluate(()=>state.conversations.map(c=>c.id).filter(id=>id==='fixture-7')),[]);
  assert.equal(await page.evaluate(()=>state.conversations.find(c=>c.id==='fixture-4').draft),'needle42 draft-only');
  await title(page,'fixture-8').click();await page.locator('#chat').waitFor();
  assert.equal(await page.evaluate(()=>state.active),'fixture-8');
  assert.deepEqual(errors,[]);
  const delta=width-876;
  for(const [name,r] of Object.entries({...ref.frames876,list:ref.listAt876})){
    let t=r.slice();
    if(['search','list','hint','rename','title','empty'].includes(name))t[2]+=delta;
    if(['搜索历史对话','openBadge','selected','跳转页码','上一页','下一页','submit'].includes(name))t[0]+=delta;
    close(geometry[name],t,name);
  }
  async function returnToHistory(number){
    const tab=page.locator('#workspace-tabs [data-tab="history"]');
    await tab.locator('.tab-label').click();
    assert(await tab.evaluate(t=>document.activeElement===t));
    assert.equal(await page.locator('#history-page').inputValue(),number);
  }
  assert(await appFocused());
  await returnToHistory('1');
  await title(page,'fixture-3').click();
  await page.locator('#history-viewport').dispatchEvent('wheel',{deltaY:120});
  assert(await appFocused());
  assert.equal(await page.locator('#history-page').inputValue(),'2');
  await page.waitForFunction(()=>state.active==='fixture-3',null,{timeout:2500});
  assert(await appFocused());
  await returnToHistory('2');
  await page.locator('#history-prev').click();
  const original=title(page,'fixture-0');
  await original.focus();
  await original.press('Enter');
  await page.waitForFunction(()=>state.active==='fixture-0',null,{timeout:2500});
  assert(await appFocused());
  assert.equal(await page.locator('#workspace-tabs [data-tab="fixture-0"]').count(),1);
  const historyTab=page.locator('#workspace-tabs [data-tab="history"]');
  await historyTab.press('Enter');
  assert(await historyTab.evaluate(t=>t===document.activeElement));
  assert.equal(await page.locator('#history-page').inputValue(),'1');
  assert.equal(await page.evaluate(()=>state.conversations.find(c=>c.id==='fixture-4').draft),'needle42 draft-only');
  assert.deepEqual(errors,[]);
  await page.close();return {width,theme,geometry,tab,reverse};
}
async function performanceSample(page){
  await prepare(page,'dark');
  const before=await page.evaluate(()=>performance.memory.usedJSHeapSize);
  return page.evaluate(async before=>{
    const t=performance.now();
    showView('history');document.querySelector('#history-list').getBoundingClientRect();
    const entry=performance.now()-t;
    await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    const settled=performance.now()-t,field=document.querySelector('#history-search');
    const filter=performance.now();field.value='needle42';field.dispatchEvent(new Event('input',{bubbles:true}));
    document.querySelector('#history-list').getBoundingClientRect();
    const search=performance.now()-filter;
    await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    const count=[...document.querySelectorAll('#history button,#history input,#history .history-title')].filter(e=>e.getBoundingClientRect().height>0).length;
    const filteredHeap=performance.memory.usedJSHeapSize;
    const nextFrame=()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    const open=performance.now();
    document.querySelector('#history [data-id="fixture-1"] .history-title').click();
    await nextFrame();
    const openMs=performance.now()-open,workspaceFocused=document.activeElement===document.querySelector('main.app');
    const header=document.querySelector('#workspace-tabs [data-tab="history"]');
    const back=performance.now();
    header.click();
    await nextFrame();
    const returnMs=performance.now()-back,headerFocused=document.activeElement===header;
    const controls=[...document.querySelectorAll('#history button,#history input,#history .history-title')].filter(e=>e.getBoundingClientRect().height>0).length;
    return {entryMs:entry,settledMs:settled,filterMs:search,visibleFilteredControls:count,netHeapBytes:filteredHeap-before,
            openMs,returnMs,workspaceFocused,headerFocused,returnControls:controls,roundTripBytes:performance.memory.usedJSHeapSize-filteredHeap};

  },before);
}
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
 try {
  const before=process.env.TEXEED_HISTORY_WORKSPACE_BASELINE;
  if(!before){
   const results=[];
   for(const theme of ['dark','light'])for(const width of [876,450])results.push(await verify(browser,width,theme));
   console.log(JSON.stringify(results));
  } else {
   const pages={before:await browser.newPage({viewport:{width:876,height:777}}),candidate:await browser.newPage({viewport:{width:876,height:777}})};
   await pages.before.goto(pathToFileURL(path.resolve(before)).href+'?test=1');await pages.candidate.goto(url);
   const pairs=[];
   // Balance runs in the first and second animation frame slots after warm-up.
   for(let i=0;i<9;i++){
    const pair={};
    for(const k of i%2?['candidate','before']:['before','candidate'])pair[k]=await performanceSample(pages[k]);
    assert(pair.candidate.workspaceFocused&&pair.candidate.headerFocused);
    if(i)pairs.push(pair);
   }
   fs.writeFileSync(process.env.TEXEED_HISTORY_WORKSPACE_REPORT,JSON.stringify({pairs},null,2)+'\n');
  }
 } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
