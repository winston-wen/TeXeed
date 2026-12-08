'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
 const browser = await chromium.launch({headless:true});
 try {
  const page = await browser.newPage({viewport:{width:480,height:720}});
  const fixture=fs.readFileSync(path.join(__dirname,'../../tests/TeXeed.Mac.Tests/ai_formula_table_native/fixture.md'),'utf8').trim();
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(answer=>{
   const c=current();
   c.turns=[{id:'pointer-fixture',question:'系数数组',answer:'表前正文。\n\n'+answer+'\n\n'+Array.from({length:36},(_,i)=>'表后第 '+i+' 段。').join('\n\n'),segments:[]}];
   c.draft='保留未发送草稿';renderConversation();
  },fixture);
  await page.evaluate(()=>document.fonts.ready);
  const table=page.locator('#pointer-fixture .table-wrap'),menu=page.locator('#answer-menu');
  const editor=page.locator('#composer'),copy=menu.locator('#copy-selection');
  const prose=page.getByText('表前正文。',{exact:true});
  const cell=table.locator('tbody tr').first().locator('td').nth(1);
  const formula=table.locator('thead th').last().locator('.math');
  const lastColumn=table.locator('tbody tr').first().locator('td').last();
  await table.evaluate(el=>{
   const reader=$('reader'),a=el.getBoundingClientRect(),r=reader.getBoundingClientRect();
   reader.scrollTop+=a.top-r.top-115;
  });
  const active=()=>page.evaluate(()=>document.activeElement.matches('#pointer-fixture table')?'table':document.activeElement.id);
  const selection=()=>page.evaluate(()=>getSelection().toString());
  const select=()=>cell.evaluate(el=>{
   const range=document.createRange();
   range.setStart(el.firstChild,0);range.setEnd(el.firstChild,5);
   const selected=getSelection();selected.removeAllRanges();selected.addRange(range);
  });
  const textPoint=(locator,index=1)=>locator.evaluate((el,i)=>{
   const r=document.createRange();
   r.setStart(el.firstChild,i);r.setEnd(el.firstChild,i+1);
   const box=r.getBoundingClientRect();return [box.left+box.width/2,box.top+box.height/2];
  },index);
  const midpoint=async el=>{
   const b=await el.boundingBox();return[b.x+b.width/2,b.y+b.height/2];
  };
  async function idle(x=90){
   await editor.focus();
   await table.evaluate((el,left)=>{getSelection().removeAllRanges();el.scrollLeft=left;},x);
  }
  async function press(pos){
   await page.mouse.move(...pos);await page.mouse.down({button:'right'});
   assert.equal(await menu.isVisible(),false);
   assert.equal(await active(),'table');
  }
  async function dismiss(focus='table',current=menu){
   const choice=current.getByRole('menuitem').first();
   await choice.hover();
   assert.equal(await choice.evaluate(el=>document.activeElement===el),true);
   await page.keyboard.press('Escape');
   assert.equal(await current.isVisible(),false);
   assert.equal(await active(),focus);
  }

  await idle();
  await press(await textPoint(cell));
  assert.equal(await selection(),'');
  assert.equal(await table.evaluate(el=>el.scrollLeft),90);
  await page.mouse.up({button:'right'});
  assert.equal(await active(),'table');
  assert.match(await selection(),/第一组记录/);
  assert.match(await selection(),/第二组记录乙/);
  assert.ok(await table.evaluate(el=>el.scrollWidth-el.clientWidth-el.scrollLeft<1));
  await dismiss();
  await page.evaluate(()=>{window.copy=text=>window.probeClipboard=text;});
  await idle();
  await press(await textPoint(cell));await page.mouse.up({button:'right'});await copy.click();
  const payload=await page.evaluate(()=>window.probeClipboard);
  assert.match(payload,/\$\(1,0,0,-1\)\$/);
  assert.ok(!payload.includes('|'));

  await idle();await select();
  const old=await selection();
  await press(await textPoint(cell));
  assert.equal(await selection(),old);
  await page.mouse.up({button:'right'});
  assert.equal(await selection(),old);
  assert.equal(await table.evaluate(el=>el.scrollLeft),90);
  await dismiss();

  await idle();await select();
  await press(await textPoint(cell,6));
  assert.equal(await selection(),'');
  await page.mouse.up({button:'right'});
  assert.match(await selection(),/第二组记录乙/);
  await dismiss();

  const right=await table.evaluate(el=>el.scrollWidth);
  await idle(right);
  await press(await midpoint(formula));
  assert.equal(await formula.evaluate(el=>getSelection().getRangeAt(0).intersectsNode(el)),true);
  const selectedFormula=await selection();
  assert.ok(selectedFormula.length);
  await page.mouse.up({button:'right'});
  assert.equal(await selection(),selectedFormula);
  await dismiss();

  await idle(right);
  const blank=await lastColumn.evaluate(el=>{const b=el.getBoundingClientRect();return[b.right-4,b.top+b.height/2]});
  await press(blank);
  assert.equal(await selection(),'');
  await page.mouse.up({button:'right'});
  assert.match(await selection(),/第二组记录乙/);
  await dismiss();

  await idle();
  await press(await textPoint(cell));
  await page.mouse.move(...await midpoint(prose),{steps:5});
  await page.mouse.up({button:'right'});
  assert.equal(await menu.isVisible(),true);
  assert.equal(await copy.isEnabled(),false);
  assert.equal(await selection(),'');
  await dismiss();

  await idle();
  await press(await textPoint(cell));
  await page.mouse.move(...await midpoint(editor),{steps:5});
  await page.mouse.up({button:'right'});
  const composerMenu=page.locator('#table-secondary-menu');
  assert.equal(await composerMenu.isVisible(),true);
  assert.deepEqual(await composerMenu.getByRole('menuitem').allTextContents(),['剪切','复制','粘贴']);
  await composerMenu.getByRole('menuitem',{name:'粘贴'}).hover();
  await page.keyboard.press('Escape');
  assert.equal(await composerMenu.isVisible(),false);
  assert.equal(await active(),'table');

  for(const rightUpFirst of [true,false]){
   await idle();
   const start=await textPoint(cell);
   await press(start);
   await page.mouse.down({button:'left'});
   await page.mouse.move(start[0]-46,start[1]-21,{steps:5});
   await page.mouse.up({button:rightUpFirst?'right':'left'});
   await page.mouse.up({button:rightUpFirst?'left':'right'});
   assert.equal(await menu.isVisible(),false);
   assert.equal(await selection(),'');
   assert.ok(Math.abs(await table.evaluate(el=>el.scrollLeft)-136)<2);
  }
  assert.equal(await editor.inputValue(),'保留未发送草稿');
  console.log('PASS table context: right down/up, previous selection, formula, focus, outside release, copy, composer and both chord releases.');
 } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
