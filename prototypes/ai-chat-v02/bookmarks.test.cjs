'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
let chromium;try{({chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright'));}catch{console.log('SKIP bookmarks browser interaction: install Playwright or set TEXEED_PLAYWRIGHT_PATH.');process.exit(0);}
(async()=>{const browser=await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});try{
 const page=await browser.newPage({viewport:{width:1000,height:820}}),errors=[];page.on('pageerror',e=>errors.push(e.message));
 await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');await page.evaluate(()=>document.fonts.ready);
 const before=await page.evaluate(()=>{const c=current();c.draft='保留已有草稿';$('composer').value=c.draft;c.turns=[{id:'bookmark-fixture',question:'合成问题',sentAt:'2026-11-03T08:00:00Z',answeredAt:'2026-11-03T08:01:00Z',answer:'# 第一标题\n\n第一处选择内容。\n\n$$a(X)=2+3X+X^2$$\n\n## 第二标题\n\n第二处选择内容。',sections:{}}];c.bookmarks=[{id:'legacy',name:'旧用户标签',turn:'bookmark-fixture',block:'bookmark-fixture-p1',scope:'block',quote:'第一处选择内容',offset:0,offsetVersion:3}];renderTurns();persist();$('reader').scrollTop=0;return {id:c.id,bookmarks:clone(c.bookmarks),other:state.conversations.find(x=>x.id!==c.id)?.id};});
 const ball=page.locator('#bookmark-ball');assert.equal(await ball.isVisible(),true);const bounds=await ball.boundingBox();await page.mouse.move(bounds.x+19,bounds.y+19);await page.mouse.down();await page.mouse.move(-500,2000,{steps:5});await page.mouse.up();const moved=await ball.boundingBox(),chat=await page.locator('#chat').boundingBox();assert(moved.x>=chat.x-1&&moved.y+moved.height<=chat.y+chat.height+1);assert.equal(await page.locator('#bookmark-panel').isHidden(),true);
 await ball.click();assert.equal(await page.locator('.bookmark-target:visible').count(),1,'不自动创建标题或公式书签');assert.equal(await page.locator('.bookmark-remove').isVisible(),true);assert.match(await page.locator('#bookmark-list').innerText(),/旧用户标签/);
 await page.locator('#bookmark-search').fill('旧用户标签');await page.keyboard.press('Enter');await page.waitForTimeout(80);assert.equal(await page.locator('#bookmark-panel').isHidden(),true,'旧用户标签可用键盘定位');
 await page.locator('.heading-toggle').first().click();await ball.click();await page.locator('#bookmark-search').fill('旧用户标签');await page.locator('.bookmark-target').click();await page.waitForTimeout(80);assert.equal(await page.locator('#bookmark-fixture-p1').isVisible(),true,'定位标签应展开所在章节');
 await page.keyboard.press('Control+g');assert.equal(await page.locator('.review-search-panel').isVisible(),true);assert.equal(await page.locator('#bookmark-panel').isVisible(),false);await page.keyboard.press('Escape');
 await page.keyboard.press('Meta+g');
 const search=page.locator('#bookmark-search');
 assert.equal(await search.evaluate(node=>document.activeElement===node),true,'⌘G focuses the bookmark search');
 await search.fill('第一处选择');
 assert.equal(await page.locator('.bookmark-target:visible').count(),1,'search uses the actual excerpt');
 await page.keyboard.press('ArrowDown');await page.keyboard.press('Tab');
 assert.equal(await search.inputValue(),'旧用户标签','Tab completes the selected label');
 await page.keyboard.press('Enter');
 assert.equal(await page.locator('#bookmark-panel').isHidden(),true);
 if(before.other){await page.evaluate(id=>openConversation(id),before.other);assert.equal(await page.evaluate(()=>current().bookmarks?.length||0),0);await page.evaluate(id=>openConversation(id),before.id);}await page.reload();assert.deepEqual(await page.evaluate(()=>current().bookmarks),before.bookmarks,'Legacy data survives conversation switch and reload');assert.equal(await page.locator('#composer').inputValue(),'保留已有草稿');await page.waitForSelector('.user-bookmark-marker:visible');
 await page.setViewportSize({width:420,height:820});await ball.click();await page.screenshot({path:path.join(__dirname,'../../artifacts/bookmark-panel-narrow.png')});assert.equal(await page.locator('#bookmark-panel').isVisible(),true);await page.keyboard.press('Escape');assert.deepEqual(errors,[]);console.log('PASS bookmark floating navigation, bounded drag, prefix and keyboard navigation, folding, legacy data preservation and new Ctrl+G');
 }finally{await browser.close();}})().catch(e=>{console.error(e);process.exitCode=1});
