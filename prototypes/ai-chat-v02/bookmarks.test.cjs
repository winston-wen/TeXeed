'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
let chromium;try{({chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright'));}catch{console.log('SKIP bookmarks browser interaction: install Playwright or set TEXEED_PLAYWRIGHT_PATH.');process.exit(0);}
(async()=>{const browser=await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});try{
 const page=await browser.newPage({viewport:{width:1000,height:820}}),errors=[];page.on('pageerror',e=>errors.push(e.message));
 await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');await page.evaluate(()=>document.fonts.ready);
 const before=await page.evaluate(()=>{const c=current();c.draft='保留已有草稿';$('composer').value=c.draft;c.turns=[{id:'bookmark-fixture',question:'合成问题',sentAt:'2026-11-03T08:00:00Z',answeredAt:'2026-11-03T08:01:00Z',answer:'# 第一标题\n\n第一处选择内容。\n\n$$a(X)=2+3X+X^2$$\n\n## 第二标题\n\n第二处选择内容。',sections:{}}];c.bookmarks=[{id:'legacy',name:'旧用户标签',turn:'bookmark-fixture',block:'bookmark-fixture-p1',scope:'block',quote:'第一处选择内容',offset:0,offsetVersion:3}];renderTurns();persist();$('reader').scrollTop=0;return {id:c.id,bookmarks:clone(c.bookmarks),other:state.conversations.find(x=>x.id!==c.id)?.id};});
 const ball=page.locator('#bookmark-ball');assert.equal(await ball.isVisible(),true);const bounds=await ball.boundingBox();for(const [x,y,hit] of [[5,5,false],[5.5,5.5,true],[31,31,false],[30.5,30.5,true],[18,.1,true],[.1,18,true]]){
  assert.equal(await ball.evaluate((n,[x,y])=>{const box=n.getBoundingClientRect();return document.elementFromPoint(box.x+x,box.y+y)===n},[x,y]),hit,JSON.stringify([x,y]));
 }
 await page.mouse.move(bounds.x+19,bounds.y+19);await page.mouse.down();await page.mouse.move(-500,2000,{steps:5});await page.mouse.up();const moved=await ball.boundingBox(),chat=await page.locator('#chat').boundingBox();assert(moved.x>=chat.x-1&&moved.y+moved.height<=chat.y+chat.height+1);assert.equal(await page.locator('#bookmark-panel').isHidden(),true);
 await ball.click();
 const edge=await page.locator('#bookmark-panel').boundingBox();
 assert(Math.abs(edge.x-chat.x-44)<.1&&Math.abs(edge.y+edge.height-chat.y-chat.height)<.1,JSON.stringify({edge,chat}));
 assert.equal(await page.locator('.bookmark-target:visible').count(),1,'不自动创建标题或公式书签');assert.equal(await page.locator('.bookmark-remove').isVisible(),true);assert.match(await page.locator('#bookmark-list').innerText(),/旧用户标签/);
 await page.locator('#bookmark-search').fill('旧用户标签');await page.keyboard.press('Enter');await page.waitForTimeout(80);assert.equal(await page.locator('#bookmark-panel').isHidden(),true,'旧用户标签可用键盘定位');
 await page.locator('.heading-toggle').first().click();await ball.click();await page.locator('#bookmark-search').fill('旧用户标签');await page.locator('.bookmark-target').click();await page.waitForTimeout(80);assert.equal(await page.locator('#bookmark-fixture-p1').isVisible(),true,'定位标签应展开所在章节');
 await page.keyboard.press('Control+g');assert.equal(await page.locator('.review-search-panel').isVisible(),true);assert.equal(await page.locator('#bookmark-panel').isVisible(),false);await page.keyboard.press('Escape');
 await page.keyboard.press('Meta+g');
 const search=page.locator('#bookmark-search');
 assert.equal(await search.evaluate(node=>document.activeElement===node),true,'⌘G focuses the bookmark search');
 await search.hover();
 const border=()=>search.evaluate(node=>getComputedStyle(node).borderTopColor);
 assert.equal(await border(),'rgb(86, 157, 229)');
 await search.blur();
 assert.equal(await border(),'rgb(126, 180, 234)');
 await search.focus();
 await page.mouse.click(chat.x+10,chat.y+4);
 assert.equal(await page.locator('#bookmark-panel').isHidden(),true);
 assert.equal(await search.evaluate(n=>n===document.activeElement),false);
 await page.keyboard.press('Meta+g');
 const hint=page.locator('.bookmark-query span');
 assert(await hint.isVisible());
 const checkBox=async(node,x,y,width,height)=>{
  const panel=await page.locator('#bookmark-panel').boundingBox(),box=await node.boundingBox();
  const actual=[box.x-panel.x,box.y-panel.y,box.width,box.height];
  assert(actual.every((n,i)=>Math.abs(n-[x,y,width,height][i])<.06),JSON.stringify(actual));
 };
 await checkBox(search,13,40.95,334,30.25);
 await checkBox(hint,22,48.095,321,15.96);
 const short=await page.locator('#bookmark-panel').evaluate(n=>{
  n.style.height='124px';
  const body=n.querySelector('.bookmark-body');body.scrollTop=1000;
  const result=[body.clientHeight,body.scrollTop];
  body.scrollTop=0;n.style.removeProperty('height');return result;
 });
 assert.equal(short[0],98);assert(short[1]>0);
 await search.fill('abcd');
 await search.evaluate(node=>{
  node.setSelectionRange(1,3);
  const data=new DataTransfer();data.setData('text/plain','首行\r\n次行');
  node.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,cancelable:true}));
 });
 assert.deepEqual(await search.evaluate(node=>[node.value,node.selectionStart,node.selectionEnd]),['a首行d',1,3]);
 assert(await hint.isHidden());
 await checkBox(page.locator('.bookmark-empty'),13,119.16,334,15.96);
 await page.keyboard.press('Tab');
 assert.equal(await page.evaluate(()=>document.activeElement.id),'bookmark-sort');
 await page.keyboard.press('F4');
 const activeStyle=await page.locator('#bookmark-sort-options [aria-selected=true]').evaluate(n=>{
  const s=getComputedStyle(n);return [s.fontFamily.includes('Microsoft YaHei'),s.color,s.backgroundColor];
 });
 assert.deepEqual(activeStyle,[true,'rgb(249, 204, 108)','rgb(75, 66, 66)']);
 const popupBox=await page.locator('#bookmark-sort-options').boundingBox();
 assert(Math.abs(popupBox.height-53.92)<.05 && popupBox.width===120);
 assert(await page.locator('[data-order=dictionary]').evaluate(n=>{
  const box=n.getBoundingClientRect();return n.contains(document.elementFromPoint(box.left+10,box.bottom-2));
 }));
 await page.keyboard.press('F4');
 await search.fill('第一处选择');
 assert.equal(await page.locator('.bookmark-target:visible').count(),1,'search uses the actual excerpt');
 await page.keyboard.press('Meta+g');
 assert.equal(await search.inputValue(),'','opening an already visible search clears its query');
 await search.fill('第一处选择');await page.keyboard.press('ArrowDown');await page.keyboard.press('Shift+Tab');
 assert.equal(await search.inputValue(),'旧用户标签','Shift+Tab completes the selected label');
 const order=page.locator('#bookmark-sort');
 const options=page.locator('#bookmark-sort-options');
 await order.focus();await page.keyboard.press('F4');await page.keyboard.press('End');
 assert.equal(await options.getByRole('option',{name:'按字典序'}).evaluate(node=>document.activeElement===node),true);
 assert.equal(await order.innerText(),'按行文顺序','moving the highlight leaves the current sort unchanged');
 await page.keyboard.press('Enter');
 assert.equal(await order.evaluate(node=>document.activeElement===node),true,'sorting preserves keyboard focus');
 assert.equal(await search.inputValue(),'旧用户标签','sorting preserves the query');
 await page.keyboard.press('Escape');
 assert.equal(await ball.evaluate(node=>document.activeElement===node),true,'Escape from the panel focuses the ball');
 await page.keyboard.press('Enter');
 assert.equal(await ball.evaluate(node=>document.activeElement===node),true,'keyboard activation keeps the ball focused');
 await page.keyboard.press('Tab');
 assert(await search.evaluate(n=>n===document.activeElement));
 await order.focus();
 for(const [key,selector] of [['Tab','.bookmark-target'],['Tab','.bookmark-remove'],['Shift+Tab','.bookmark-target'],
  ['Shift+Tab','#bookmark-sort'],['Tab','.bookmark-target'],['Tab','.bookmark-remove'],['Tab','#reader']]){
  await page.keyboard.press(key);
  assert(await page.evaluate(s=>document.activeElement.matches(s),selector),selector);
 }
 await search.fill('无匹配的书签');
 await page.keyboard.press('Tab');
 assert(await order.evaluate(n=>n===document.activeElement));
 await page.keyboard.press('Tab');
 assert.equal(await page.evaluate(()=>document.activeElement.id),'reader');
 await ball.click();
 const composer=page.locator('#composer');
 await composer.focus();await ball.click();
 assert.equal(await composer.evaluate(node=>document.activeElement===node),true,'a mouse click on the ball preserves composer focus');
 await page.keyboard.press('Escape');
 assert.equal(await ball.evaluate(node=>document.activeElement===node),true,'Escape from the composer focuses the ball');
 assert.equal(await page.locator('#bookmark-panel').isHidden(),true,'Escape from the composer closes the shelf');
 await page.keyboard.press('Meta+g');await search.fill('旧用户标签');
 await page.keyboard.press('Enter');
 assert.equal(await page.locator('#bookmark-panel').isHidden(),true);
 assert.equal(await page.evaluate(()=>document.activeElement===document.body),true,'jump focus returns to the window');
 await page.evaluate(()=>{
  const conversation=current();
  for(let index=1;index<8;index++)conversation.bookmarks.push({...conversation.bookmarks[0],id:'page-'+index,name:'第 '+index+' 项'});
  renderTurns();
 });
 await composer.focus();await page.keyboard.press('Meta+g');
 const rows=page.locator('.bookmark-target');
 const shortPanel=page.locator('#bookmark-panel');
 await shortPanel.evaluate(n=>n.style.height='176.71px');
 await page.locator('#bookmark-sort').focus();
 await page.keyboard.press('Tab');
 await page.keyboard.press('Home');
 await page.keyboard.press('ArrowDown');
 assert(Math.abs(await page.locator('.bookmark-body').evaluate(n=>n.scrollTop)-29.03)<1);
 await shortPanel.evaluate(n=>n.style.removeProperty('height'));
 await page.keyboard.press('Meta+g');
 await search.fill('第 2 项');await page.keyboard.press('ArrowDown');await page.keyboard.press('Tab');
 await page.keyboard.press('Meta+g');
 assert.equal(await page.locator('.bookmark-target[aria-selected=true]').textContent(),'第 2 项  第一处选择内容');
 await search.focus();
 const list=page.locator('#bookmark-list');
 await list.evaluate(node=>{
  node.scrollTop=0;
  node.dispatchEvent(new WheelEvent('wheel',{deltaMode:WheelEvent.DOM_DELTA_LINE,deltaY:1,cancelable:true}));
 });
 assert.equal(await list.evaluate(node=>Math.round(node.scrollTop/39.29)),3);
 assert.equal(await page.evaluate(()=>document.activeElement.id),'bookmark-search');
 await rows.first().focus();await page.keyboard.press('Home');
 const pages=[];
 for(const key of ['PageDown','PageDown','PageDown','PageUp']){
  await page.keyboard.press(key);
  pages.push(await rows.evaluateAll(nodes=>nodes.indexOf(document.activeElement)));
 }
 assert.deepEqual(pages,[1,3,5,4]);
 const count=await rows.count();
 await page.keyboard.press('Tab');
 await page.keyboard.press('Enter');
 assert(await page.locator('#bookmark-panel').isHidden());
 await ball.click();
 assert.equal(await rows.count(),count);
 const temporary=page.locator('[data-remove-bookmark^="page-"]').first();
 await temporary.press('Space');
 assert.equal(await rows.count(),count-1);
 assert(await page.evaluate(()=>document.activeElement.matches('.bookmark-target')));
 await order.focus();await page.keyboard.press('Alt+ArrowDown');await page.keyboard.press('Home');
 await page.keyboard.press('Escape');
 assert.equal(await page.locator('#bookmark-panel').isHidden(),true);
 assert.equal(await page.evaluate(()=>current().bookmarkSort),'dictionary','Escape keeps the previous sort');
 await page.evaluate(()=>{current().bookmarks=current().bookmarks.filter(bookmark=>!bookmark.id.startsWith('page-'));persist();});
 if(before.other){await page.evaluate(id=>openConversation(id),before.other);assert.equal(await page.evaluate(()=>current().bookmarks?.length||0),0);await page.evaluate(id=>openConversation(id),before.id);}await page.reload();assert.deepEqual(await page.evaluate(()=>current().bookmarks),before.bookmarks,'Legacy data survives conversation switch and reload');assert.equal(await page.locator('#composer').inputValue(),'保留已有草稿');await page.waitForSelector('.user-bookmark-marker:visible');
 await page.setViewportSize({width:420,height:820});await ball.click();await page.screenshot({path:path.join(__dirname,'../../artifacts/bookmark-panel-narrow.png')});assert.equal(await page.locator('#bookmark-panel').isVisible(),true);await page.keyboard.press('Escape');assert.deepEqual(errors,[]);console.log('PASS bookmark floating navigation, bounded drag, prefix and keyboard navigation, folding, legacy data preservation and new Ctrl+G');
 }finally{await browser.close();}})().catch(e=>{console.error(e);process.exitCode=1});
