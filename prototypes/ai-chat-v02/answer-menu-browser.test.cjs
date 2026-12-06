'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
(async()=>{const browser=await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});try{
 const page=await browser.newPage({viewport:{width:1000,height:800}}),errors=[];page.setDefaultTimeout(5000);page.on('pageerror',e=>errors.push(e.message));
 await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
 await page.evaluate(()=>{Object.defineProperty(navigator,'clipboard',{configurable:true,value:{writeText:async value=>window.copied=value}});state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};const c=current();c.draft='原会话未发送草稿';c.entries=[];c.turns=[{id:'menu-origin',question:'原问题',answer:'第一段包含需要选中的文字。\n\n第二段需要单独复制。\n\n公式 $x+y$。\n\n![示例图](assets/flight-comparison.svg)\n\n| 甲 | 乙 |\n|---|---|\n| 一 | 二 |\n\n# 示例标题',segments:[]}];c.bookmarks=[{id:'old-user-bookmark',kind:'user',name:'旧用户标签',turn:'menu-origin',block:'menu-origin-p0',scope:'block',quote:'第一段',offset:0,offsetVersion:3}];renderConversation();});
 await page.waitForTimeout(350);
 for(const [selector,expected] of [['#menu-origin-p0 p','text'],['#menu-origin-p2 .math','default'],
  ['#menu-origin-p5 h1','pointer'],['#menu-origin .question-text','text']]){
  assert.equal(await page.locator(selector).first().evaluate(el=>getComputedStyle(el).cursor),expected,selector);
 }
 const answerMenu=page.locator('#answer-menu');
 const second=page.locator('#menu-origin-p1 p');
 await second.scrollIntoViewIfNeeded();
 const press=await second.evaluate(node=>{
  const range=document.createRange(),first=document.querySelector('#menu-origin-p0 p').firstChild;
  range.setStart(first,0);range.setEnd(first,5);getSelection().removeAllRanges();getSelection().addRange(range);
  const box=node.getBoundingClientRect();return {x:box.x+30,y:box.y+box.height/2};
 });
 await page.mouse.move(press.x,press.y);
 await page.mouse.down({button:'right'});
 assert.equal(await answerMenu.isHidden(),true,'press must not open a context menu');
 assert.equal(await page.evaluate(()=>getSelection().isCollapsed),true,'outside press must collapse selection before release');
 await page.mouse.up({button:'right'});
 const p=await answerMenu.boundingBox();
 assert.ok(p&&Math.abs(p.x-press.x)<1&&Math.abs(p.y-press.y)<1,'opens from the pointer');
 assert.ok(Math.abs(p.width-155.2)<.1&&Math.abs(p.height-216.92)<.2,'compact WPF surface');
 assert.ok(Math.abs(await page.locator('#annotate').evaluate(el=>parseFloat(getComputedStyle(el).paddingLeft))-28)<.1);
 assert.equal(await page.locator('#copy-selection').evaluate(el=>getComputedStyle(el).opacity),'0.4');
 await page.keyboard.press('ArrowDown');
 assert.equal(await page.evaluate(()=>document.activeElement.id),'annotate');
 await page.keyboard.press('ArrowDown');
 assert.equal(await page.evaluate(()=>document.activeElement.id),'copy-answer','keyboard skips disabled commands');
 await page.keyboard.press('Tab');
 assert.equal(await page.evaluate(()=>document.activeElement.id),'revise-here','keyboard crosses the separator');
 await page.keyboard.press('Escape');
 assert.equal(await answerMenu.isHidden(),true);
 assert.equal(await page.evaluate(()=>document.activeElement.id),'reader');
 await page.keyboard.down('Control');
 await page.mouse.down();
 assert.equal(await answerMenu.isHidden(),true,'Control-click must not open on press');
 await page.mouse.up();
 await page.keyboard.up('Control');
 assert.equal(await answerMenu.isVisible(),true,'Control-click opens the same owned menu on release');
 await page.keyboard.press('Escape');
 const menu=async(selector,selection='none')=>{await page.locator(selector).first().scrollIntoViewIfNeeded();await page.waitForTimeout(200);return page.evaluate(({selector,selection})=>{const target=document.querySelector(selector),sel=getSelection();sel.removeAllRanges();let rect=target.getBoundingClientRect();if(selection!=='none'){const r=document.createRange(),first=document.querySelector('#menu-origin-p0 p').firstChild,last=document.querySelector('#menu-origin-p1 p').firstChild;r.setStart(first,0);r.setEnd(selection==='cross'?last:first,selection==='cross'?4:5);sel.addRange(r);rect=Array.from(r.getClientRects()).at(-1);}target.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:rect.left+rect.width/2,clientY:rect.top+rect.height/2}));},{selector,selection});};
 await menu('#menu-origin-p1 p','cross');
 assert.deepEqual(await page.locator('#answer-menu button:visible').allTextContents(),['批注到当前会话','开辟新会话','添加标签','复制所选','复制所在段落','整理这一段','请 AI 改这一轮','编辑历史']);
 assert.equal(await page.locator('#stop-answer-marking').isHidden(),true,'尚未进入批注模式时隐藏退出命令');
 if(process.env.TEXEED_ANSWER_MENU_SCREENSHOT)await page.screenshot({path:process.env.TEXEED_ANSWER_MENU_SCREENSHOT});
 await page.locator('#copy-answer').click();assert.equal(await page.evaluate(()=>window.copied),'第二段需要单独复制。');
 await menu('#menu-origin-p0 p','single');await page.locator('#copy-selection').click();assert.equal(await page.evaluate(()=>window.copied),'第一段包含');
 async function keyboardMenu(selector,length){
  const target=page.locator(selector).first();
  await target.scrollIntoViewIfNeeded();
  await page.waitForTimeout(200);
  await target.evaluate((node,length)=>{
   document.querySelector('#reader').focus({preventScroll:true});
   const caret=document.createRange(),text=node.firstChild;
   caret.setStart(text,0);caret.setEnd(text,length);
   getSelection().removeAllRanges();getSelection().addRange(caret);
  },length);
  await page.keyboard.press('Shift+F10');
  assert.equal(await page.locator('#answer-menu').isVisible(),true,selector);
  assert.equal(await page.evaluate(()=>document.activeElement.id),'reader');
 }
 await keyboardMenu('#menu-origin-p0 p',5);
 assert.equal(await page.locator('#bookmark-selection').isEnabled(),true);
 await page.locator('#copy-selection').click();assert.equal(await page.evaluate(()=>window.copied),'第一段包含');
 await keyboardMenu('#menu-origin-p1 p',0);
 assert.equal(await page.locator('#copy-selection').isDisabled(),true);
 assert.equal(await page.locator('#branch-conversation').isDisabled(),true);
 await page.locator('#copy-answer').click();assert.equal(await page.evaluate(()=>window.copied),'第二段需要单独复制。');
 await keyboardMenu('#menu-origin-p4 td',1);
 await page.locator('#copy-selection').click();assert.equal(await page.evaluate(()=>window.copied),'一');
 await keyboardMenu('#menu-origin-p4 td',0);
 assert.equal(await page.locator('#bookmark-selection').isDisabled(),true);
 await page.locator('#copy-answer').click();assert.equal(await page.evaluate(()=>window.copied),'一');
 await menu('#menu-origin-p2 .math');assert.equal(await page.evaluate(()=>context.quote),'$x+y$');
 await page.locator('#copy-selection').click();assert.equal(await page.evaluate(()=>window.copied),' $x+y$ ');
 await menu('#menu-origin-p2 .math');await page.locator('#copy-answer').click();assert.equal(await page.evaluate(()=>window.copied),'公式 $x+y$ 。');
 await menu('#menu-origin-p3 img');assert.equal(await page.evaluate(()=>context.quote),'[图片] 示例图');
 assert.equal(await page.evaluate(()=>context.endMediaIndex),0);
 await page.locator('#copy-selection').click();assert.equal(await page.evaluate(()=>window.copied),'[图片] 示例图');
 assert.equal(await page.evaluate(()=>renderRichText('![内嵌四色](data:image/png;base64,AA==)')).then(html=>html.trim()),'<p>[图片] 内嵌四色</p>');
 await menu('#menu-origin-p0 p','single');await page.locator('#bookmark-selection').click();await page.locator('#bookmark-name').fill('选择内容标签');await page.locator('#bookmark-save').click();assert.equal(await page.evaluate(()=>current().bookmarks.some(b=>b.name==='选择内容标签')),true);await page.waitForSelector('.user-bookmark-marker');await page.locator('#bookmark-ball').click();assert.equal(await page.locator('#bookmark-list').getByText('选择内容标签').isVisible(),true);assert.equal(await page.locator('#bookmark-list').getByText('旧用户标签').isVisible(),true);assert.equal(await page.locator('#bookmark-list .bookmark-target').count(),2,'标题与公式不能自动生成书签');await page.locator('#bookmark-ball').click();
 await menu('#menu-origin-p0 p','single');await page.locator('#annotate').click();assert.equal(await page.evaluate(()=>current().entries.length),1);assert.equal(await page.locator('#annotation-editor').isVisible(),true);await page.locator('#send-annotation').click();assert.equal(await page.evaluate(()=>current().entries[0].question),'');assert.equal(await page.locator('#composer').inputValue(),'原会话未发送草稿');
 await menu('#menu-origin-p0 p','single');await page.locator('#annotate').click();assert.equal(await page.locator('#annotation-editor').isVisible(),true);await page.locator('#annotation-input').fill('批注草稿');await page.locator('#send-annotation').click();
 await menu('#menu-origin-p0 p');await page.locator('#annotate').click();assert.equal(await page.evaluate(()=>answerMarking),true);assert.match(await page.locator('#thread').evaluate(el=>getComputedStyle(el.querySelector('.answer p')).cursor),/pen\.svg/);
 assert.equal(await page.locator('#menu-origin .question-text').evaluate(el=>getComputedStyle(el).cursor),'text');
 assert.match(await page.locator('#menu-origin-p5 h1').evaluate(el=>getComputedStyle(el).cursor),/pen\.svg/);
 await menu('#menu-origin-p4 td');assert.ok(Math.abs((await answerMenu.boundingBox()).height-358.125)<.3,'table opens with the inherited reading line height');await page.keyboard.press('Escape');
 await menu('#menu-origin-p0 p');assert.ok(Math.abs((await answerMenu.boundingBox()).height-358.125)<.3,'marking menu uses the reading line height');await page.keyboard.press('Escape');
 assert.equal(await page.evaluate(()=>answerMarking),true,'first Escape closes only the popup');
 await page.evaluate(()=>{getSelection().removeAllRanges();document.querySelector('#menu-origin-p0 p').dispatchEvent(new PointerEvent('pointerup',{bubbles:true,button:0}));});assert.equal(await page.evaluate(()=>current().entries.length),2,'未选择任何内容不能创建批注');
 await page.evaluate(()=>{const p=document.querySelector('#menu-origin-p0 p'),r=document.createRange();r.setStart(p.firstChild,0);r.setEnd(p.firstChild,1);getSelection().removeAllRanges();getSelection().addRange(r);p.dispatchEvent(new PointerEvent('pointerup',{bubbles:true,button:0}));});assert.equal(await page.evaluate(()=>current().entries.length),3);assert.equal(await page.locator('#annotation-editor').isVisible(),true);await page.locator('#send-annotation').click();await page.keyboard.press('Escape');assert.equal(await page.evaluate(()=>answerMarking),false);
 await menu('#menu-origin-p0 p');await page.locator('#annotate').click();await page.keyboard.press('Escape');assert.equal(await page.locator('#status').textContent(),'已退出回答批注模式。');await page.waitForTimeout(3150);assert.equal(await page.locator('#status').isHidden(),true,'退出提示须自动收起');
 await menu('#menu-origin-p0 p');await page.locator('#annotate').click();await page.keyboard.press('Escape');await page.evaluate(()=>status('新的状态提示'));await page.waitForTimeout(3150);assert.equal(await page.locator('#status').textContent(),'新的状态提示','旧计时器不能清除新状态');
 await menu('#menu-origin-p0 p');await page.locator('#annotate').click();await page.evaluate(()=>status(''));await page.keyboard.press('Escape');assert.equal(await page.locator('#status').textContent(),'已退出回答批注模式。','空状态退出时仍应短暂提示');
 await menu('#menu-origin-p0 p');await page.locator('#annotate').click();await page.evaluate(()=>status('保存失败'));await page.keyboard.press('Escape');assert.equal(await page.locator('#status').textContent(),'保存失败','退出不得覆盖更重要的新状态');
 const selectedRect=await page.evaluate(()=>{const p=document.querySelector('#menu-origin-p0 p'),r=document.createRange();r.setStart(p.firstChild,0);r.setEnd(p.firstChild,3);getSelection().removeAllRanges();getSelection().addRange(r);const box=r.getBoundingClientRect();return {x:box.left+box.width/2,y:box.top+box.height/2};});await page.mouse.click(selectedRect.x,selectedRect.y,{button:'right'});await page.locator('#annotate').click();assert.equal(await page.locator('#annotation-editor').isVisible(),true,'在选区内右击应保留选区');await page.locator('#send-annotation').click();
 await page.evaluate(()=>{const p=document.querySelector('#menu-origin-p0 p'),r=document.createRange();r.setStart(p.firstChild,0);r.setEnd(p.firstChild,3);getSelection().removeAllRanges();getSelection().addRange(r);});await page.locator('#menu-origin-p1 p').click({button:'right'});await page.locator('#annotate').click();assert.equal(await page.locator('#annotation-editor').isHidden(),true,'右击其他段落不能使用旧选区');assert.equal(await page.evaluate(()=>answerMarking),true);assert.equal(await page.evaluate(()=>current().entries.length),4);await page.keyboard.press('Escape');
 for(const selector of ['#menu-origin-p2 .math','#menu-origin-p3 img','#menu-origin-p4 table']){await menu(selector);const ctx=await page.evaluate(()=>context);assert.ok(ctx.quote,selector);assert.ok(ctx.paragraph,selector);}
 for(const [selector,name] of [['#menu-origin-p2 .math','公式标签'],['#menu-origin-p3 img','图片标签'],['#menu-origin-p4 table','表格标签']]){await menu(selector);assert.equal(await page.locator('#bookmark-selection').isEnabled(),true,name);await page.locator('#bookmark-selection').click();await page.locator('#bookmark-name').fill(name);await page.locator('#bookmark-save').click();assert.equal(await page.evaluate(name=>current().bookmarks.some(b=>b.name===name&&b.scope==='media'),name),true);}
 await page.evaluate(()=>{const first=document.querySelector('#menu-origin-p0 p').firstChild,r=document.createRange();r.setStart(first,0);r.setEnd(first,3);getSelection().removeAllRanges();getSelection().addRange(r);const target=document.querySelector('#menu-origin-p2 .math'),rect=target.getBoundingClientRect();target.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:rect.left+rect.width/2,clientY:rect.top+rect.height/2}));});await page.locator('#bookmark-selection').click();await page.locator('#bookmark-name').fill('旧选区旁的公式');await page.locator('#bookmark-save').click();assert.equal(await page.evaluate(()=>current().bookmarks.find(b=>b.name==='旧选区旁的公式').scope),'media');
 await page.reload();await page.waitForTimeout(250);await page.evaluate(()=>Object.defineProperty(navigator,'clipboard',{configurable:true,value:{writeText:async value=>window.copied=value}}));assert.equal(await page.locator('#composer').inputValue(),'原会话未发送草稿');
 for(const [selector,name] of [['#menu-origin-p2 .math','公式标签'],['#menu-origin-p3 img','图片标签'],['#menu-origin-p4 table','表格标签']]){await page.locator('#bookmark-ball').click();await page.locator('#bookmark-search').fill(name);await page.locator('#bookmark-list').getByText(name).click();assert.equal(await page.locator('#bookmark-panel').isHidden(),true);await page.waitForTimeout(150);assert.equal(await page.locator(selector).evaluate(el=>{const rect=el.getBoundingClientRect(),view=document.querySelector('#reader').getBoundingClientRect();return rect.bottom>view.top&&rect.top<view.bottom}),true,name+' 应定位到来源');}
 await menu('#menu-origin-p4 td');await page.locator('#copy-selection').click();assert.equal(await page.evaluate(()=>window.copied),'甲\n乙\n一\n二\n');
 await menu('#menu-origin-p4 td');await page.locator('#copy-answer').click();assert.equal(await page.evaluate(()=>window.copied),'一');
 await menu('#menu-origin-p0 p','single');const originalId=await page.evaluate(()=>current().id);await page.evaluate(()=>{window.oldSetItem=Storage.prototype.setItem;Storage.prototype.setItem=()=>{throw new DOMException('denied','QuotaExceededError')}});await page.locator('#branch-conversation').click();assert.equal(await page.evaluate(()=>current().id),originalId);assert.equal(await page.locator('#composer').inputValue(),'原会话未发送草稿');await page.evaluate(()=>Storage.prototype.setItem=window.oldSetItem);
 await menu('#menu-origin-p0 p','single');await page.locator('#branch-conversation').click();assert.equal(await page.locator('#branch-origin-return').count(),1);assert.equal(await page.evaluate(()=>current().inheritedContext[0].question),'原问题');assert.equal(await page.evaluate(()=>current().entries[0].sourceLocked),true);
 const child=await page.evaluate(()=>current().id);await page.locator('#branch-origin-return').click();assert.equal(await page.locator('#composer').inputValue(),'原会话未发送草稿');assert.equal(await page.evaluate(()=>current().entries.some(e=>e.question==='批注草稿')),true);
 await page.evaluate(id=>openConversation(id),child);await page.locator('#composer').fill('追问');await page.evaluate(()=>{window.oldSetItem=Storage.prototype.setItem;Storage.prototype.setItem=()=>{throw new DOMException('denied','QuotaExceededError')}});await page.locator('#send').click();assert.equal(await page.locator('#composer').inputValue(),'追问');assert.equal(await page.evaluate(()=>current().turns.length),0);assert.equal(await page.evaluate(()=>current().entries[0].sourceLocked),true);await page.evaluate(()=>Storage.prototype.setItem=window.oldSetItem);await page.locator('#send').click();assert.equal(await page.evaluate(()=>current().turns.length),1,await page.locator('#status').textContent());assert.equal(await page.evaluate(()=>current().turns[0].request.inheritedContext[0].question),'原问题');assert.equal(await page.evaluate(()=>current().turns[0].annotations[0].sourceLocked),true);assert.equal(await page.locator('#branch-origin-return').count(),0);
 await page.evaluate(()=>{const old=state.conversations.find(c=>c.turns.some(t=>t.id==='menu-origin'));openConversation(old.id)});assert.equal(await page.locator('#composer').inputValue(),'原会话未发送草稿');
 for(const [selector,preview] of [['#menu-origin-p2 .math','.branch-origin-view .katex'],['#menu-origin-p3 img','.branch-origin-view img'],['#menu-origin-p4 table','.branch-origin-view table']]){await menu(selector);await page.locator('#branch-conversation').click();assert.equal(await page.locator(preview).count()>0,true,selector+' 来源预览');await page.locator('#branch-origin-return').click();assert.equal(await page.locator('#composer').inputValue(),'原会话未发送草稿');}
 await page.evaluate(()=>{
  current().turns.push({id:'menu-rich',question:'富表复制',answer:'| 甲 | 乙 | 丙 |\n|---|---|---|\n| 一 | | $x+2$ |\n| 二 | | |',segments:[]});
  renderConversation();
 });
 await menu('#menu-rich-p0 td');await page.locator('#copy-selection').click();
 assert.equal(await page.evaluate(()=>window.copied),'甲\n乙\n丙\n一\n $x+2$ \n二\n');
 assert.deepEqual(errors,[]);console.log('PASS answer menu order, pointer paragraph, media, annotations, inherited context, protected origin and drafts');
}finally{await browser.close()}})().catch(e=>{console.error(e);process.exitCode=1});
