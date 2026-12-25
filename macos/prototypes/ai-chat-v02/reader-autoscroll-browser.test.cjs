'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const fixture=process.env.TEXEED_READER_AUTOSCROLL_FIXTURE;
 const turns=fixture?JSON.parse(fs.readFileSync(fixture,'utf8')).ai.turns:
   Array.from({length:30},(_,index)=>({fixtureId:'turn-'+index,question:'Question '+index,
    answer:Array(4).fill('Readable synthetic text for scrolling.').join('\n\n'),sentAt:'1970-01-01T00:00:00Z'}));
 const browser=await chromium.launch({headless:true});
 try {
  const page=await browser.newPage({viewport:{width:850,height:700}}),errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(source=>{
   const c=current();c.turns=source.map(turn=>({id:turn.fixtureId,question:turn.question,answer:turn.answer,sentAt:turn.sentAt,segments:[]}));
   c.draft='unsent draft';c.entries=[];renderConversation();
  },turns);
  const reader=page.locator('#reader'),composer=page.locator('#composer'),marker=page.locator('.autoscroll-indicator');
  await reader.evaluate(async node=>{await document.fonts.ready;node.scrollTop=2519;});
  await composer.focus();
  const view=await reader.boundingBox(),x=Math.round(view.x+view.width-26),y=Math.round(view.y+view.height/2);
  const offset=()=>reader.evaluate(node=>node.scrollTop);
  const before=await offset(),initialVersion=await page.evaluate(()=>readingRestoreVersion);
  await page.mouse.click(x,y,{button:'middle'});await marker.waitFor();
  await page.mouse.move(x,y+12);await page.waitForTimeout(80);
  assert.equal(await offset(),before);assert.equal(await page.evaluate(()=>readingRestoreVersion),initialVersion);
  await page.mouse.move(x,y+13);
  await page.waitForFunction(old=>document.querySelector('#reader').scrollTop>old,before);
  assert.equal(await page.evaluate(()=>readingRestoreVersion),initialVersion+1);
  await page.mouse.move(x,y+100);
  await page.waitForFunction(old=>document.querySelector('#reader').scrollTop>old+40,before);
  await page.mouse.move(x,y+8);const lower=await offset();
  await page.mouse.wheel(0,48);
  await page.waitForFunction(old=>document.querySelector('#reader').scrollTop>=old+45,lower);
  await marker.waitFor();assert.equal(await composer.inputValue(),'unsent draft');
  assert.equal(await composer.evaluate(node=>document.activeElement===node),true);
  await page.keyboard.press('Escape');await marker.waitFor({state:'detached'});
  await page.mouse.move(x,y);await page.mouse.down({button:'middle'});await page.mouse.move(x,y+50);
  await page.mouse.up({button:'middle'});await marker.waitFor({state:'detached'});
  await composer.click({button:'middle'});assert.equal(await marker.count(),0);
  assert.deepEqual(errors,[]);
  console.log('PASS Chromium native reader middle click, 12/13 threshold, wheel, drag release, focus, and draft.');
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1});
