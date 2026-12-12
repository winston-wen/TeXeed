'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const ref=require('../../tests/performance-baselines/macos-ai-recent-menu-20261207/kuma.json');
const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
const stamp=time=>ref.fixtureDate+'T'+time+ref.offset;
const data=ref.fixture.map(([title,send,updated],i)=>({id:'recent-'+i,title,updatedAt:stamp(updated),next:2,entries:[],
  draft:i===0||i===6?'保留这份草稿':'',turns:send?[{id:'turn-'+i,question:'夹具问题',answer:'夹具回答',sentAt:stamp(send),answeredAt:stamp(send)}]:[]}));
const pos=(r)=>[r.x,r.y,r.width,r.height];
const equalNear=(geometry,expected,label,tolerance=.08)=>assert(
  geometry.length===expected.length&&geometry.every((v,i)=>Math.abs(v-expected[i])<tolerance),
  label+': '+geometry+' versus '+expected);
const item=page=>page.locator('#ai-history-menu button');
const focus=page=>page.evaluate(()=>document.activeElement.id||document.activeElement.className);
const body=page=>page.locator('#composer');
async function openState(page,theme) {
  await page.evaluate(({data,theme})=>{
    document.documentElement.dataset.theme=theme;
    state.conversations=data;state.active='recent-6';openTabs=['recent-6'];openConversation('recent-6');
  },{data,theme});
}
async function openMenus(page){
 await body(page).focus();
 await page.locator('#ai-menu-button').click();
 await page.locator('#ai-recent').hover();
 await page.locator('#ai-history-menu').waitFor();
}
async function verify(browser,theme){
 const page=await browser.newPage({viewport:{width:876,height:777}});
 const errors=[];page.on('pageerror',e=>errors.push(e.message));
 await page.goto(url);await openState(page,theme);await body(page).focus();
 await page.locator('#ai-menu-button').click();
 assert.equal(await focus(page),'ai-menu-button');
 const main=await page.locator('#ai-menu').boundingBox();
 equalNear(pos(main).slice(2),ref.menuSize,'level 1');
 const top=await page.locator('#ai-menu-button').boundingBox();
 assert.equal(main.y,top.y+top.height);
 await page.locator('#ai-recent').hover();
 assert.equal(await focus(page),'ai-recent');
 assert.deepEqual(await item(page).allTextContents(),ref.captions.concat('管理 AI 会话历史'));
 const recent=await page.locator('#ai-history-menu').boundingBox(),parent=await page.locator('#ai-recent').boundingBox();
 equalNear(pos(recent).slice(2),ref.recentSize,'level 2',.24);
 equalNear(pos(recent).slice(0,2),[parent.x+parent.width-1,parent.y],'level 2 anchor');
 const rows=[];
 for(let i=0;i<6;i++){
  const cell=await item(page).nth(i).boundingBox();
  const local=[cell.x-recent.x,cell.y-recent.y,cell.width,cell.height];rows.push(local);
  equalNear(local,ref.rows[i],'row '+i,.24);
 }
 const sep=await page.locator('#ai-history-menu hr').boundingBox();
 equalNear([sep.x-recent.x,sep.y-recent.y,sep.width,sep.height],ref.separatorPaint,'separator',.45);
 const captures=[];
 for(let i=0;i<5;i++){
  await item(page).nth(i).hover();
  assert.equal(await page.locator('#ai-history-tooltip').isVisible(),false);
  if(i===0){await page.waitForTimeout(750);assert.equal(await page.locator('#ai-history-tooltip').isVisible(),false);}
  await page.locator('#ai-history-tooltip').waitFor({timeout:2000});
  const lines=await page.locator('#ai-history-tooltip > div').allTextContents();
  assert.deepEqual(lines,[ref.fixture[i][0],ref.timeLabel+ref.fixture[i][1]]);
  captures.push(lines);
 }
 await page.keyboard.press('Escape');assert.equal(await focus(page),'ai-recent');
 assert.equal(await page.locator('#ai-history-menu').isVisible(),false);
 assert.equal(await page.locator('#ai-menu').isVisible(),true);
 await page.keyboard.press('Escape');assert.equal(await focus(page),'ai-menu-button');
 assert.equal(await page.locator('#ai-menu').isVisible(),false);
 await page.keyboard.press('Escape');assert.equal(await focus(page),'composer');
 await openMenus(page);await body(page).click();
 assert.equal(await focus(page),'composer');
 assert.equal(await page.locator('#ai-history-menu').isVisible(),false);
 assert.equal(await page.locator('#ai-menu').isVisible(),false);
 await openMenus(page);
 const first=await item(page).first().boundingBox();
 await page.mouse.move(first.x+30,first.y+12);
 await page.mouse.down();
 assert.equal(await page.evaluate(()=>document.activeElement.dataset.recent),'recent-0');
 assert.equal(await page.evaluate(()=>state.active),'recent-6');
 await page.mouse.up();
 await page.waitForFunction(()=>state.active==='recent-0');
 assert(await page.evaluate(()=>document.activeElement===document.querySelector('main.app')));
 assert.equal(await page.locator('#ai-history-menu').isVisible(),false);
 assert.equal(await page.locator('#ai-menu').isVisible(),false);
 assert.equal(await body(page).inputValue(),'保留这份草稿');
 const create=async()=>{await page.locator('#ai-menu-button').click();await page.locator('#ai-new').click();};
 await create();
 const blank=await page.evaluate(()=>state.active);
 await create();
 assert.equal(await page.evaluate(()=>state.active),blank);
 assert.equal(await focus(page),'composer');
 await body(page).fill('独立草稿');
 await create();
 assert.notEqual(await page.evaluate(()=>state.active),blank);
 await page.evaluate(id=>{showHistory();openConversation(id);},blank);
 assert.equal(await body(page).inputValue(),'独立草稿');
 assert.deepEqual(errors,[]);
 await page.close();return {theme,main:pos(main),recent:pos(recent),rows,tooltips:captures};
}
async function measure(page){
 await openState(page,'dark');
 return page.evaluate(async()=>{
  const before=performance.memory.usedJSHeapSize,start=performance.now();
  $('ai-menu-button').click();$('ai-recent').click();$('ai-history-menu').getBoundingClientRect();
  const sync=performance.now()-start;
  await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
  const settled=performance.now()-start;
  const commands=$('ai-history-menu').querySelectorAll('button').length;
  const heap=performance.memory.usedJSHeapSize-before;
  hideAiMenu();return {menuSyncMs:sync,menuSettledMs:settled,visibleCommands:commands,netHeapBytes:heap};
 });
}
(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
 try{
  const baseline=process.env.TEXEED_RECENT_MENU_BASELINE;
  if(!baseline){
   const results=[];for(const theme of ['dark','light'])results.push(await verify(browser,theme));
   console.log(JSON.stringify(results));
  }else{
   const old=await browser.newPage({viewport:{width:876,height:777}}),current=await browser.newPage({viewport:{width:876,height:777}}),pairs=[];
   await old.goto(pathToFileURL(path.resolve(baseline)).href+'?test=1');await current.goto(url);
   for(let i=0;i<8;i++){
    const order=i%2?[['candidate',current],['before',old]]:[['before',old],['candidate',current]],pair={};
    for(const [label,page] of order)pair[label]=await measure(page);
    if(i)pairs.push(pair);
   }
   fs.writeFileSync(process.env.TEXEED_RECENT_MENU_REPORT,JSON.stringify({pairs},null,2)+'\n');
  }
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
