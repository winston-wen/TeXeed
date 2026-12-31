'use strict';
const {chooseHistoryVersion}=require('./history-picker-test.cjs');
const assert=require('node:assert/strict');
const fs=require('node:fs'), path=require('node:path'), {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

async function editFromFooter(page, id){
  const footer=page.locator('#'+id+' .turn-footer');
  await footer.scrollIntoViewIfNeeded();
  await footer.click({button:'right'});
  await page.getByRole('menuitem',{name:'整理这一轮',exact:true}).click();
}

async function checkEditedStrong(page){
 const source=String.raw`要点： \eqref{eq:recover} 用的是 $w'$，却能恢复从 $w_1$ 提取的位。 看公式 \eqref{eq:products} 的第一行和最后一行。`;
 await page.evaluate(source=>{
   current().turns=[{id:'bold',question:'怎样恢复？',segments:[],
     answer:source+'\n\n'+String.raw`$$w=x\label{eq:recover}$$`+'\n\n'+String.raw`$$v=x\label{eq:products}$$`}];
   renderConversation();persist();
 },source);
 const field=page.locator('[data-id="bold-p0"] .words'),reading=page.locator('#bold-p0 p');
 await editFromFooter(page,'bold');
 assert.equal(await field.locator('.revision-equation-ref[contenteditable=false]').count(),2);
 async function insertAfter(text){
   await field.evaluate((el,text)=>{
     const node=[...el.childNodes].find(n=>n.nodeType===3&&n.data.includes(text));
     getSelection().collapse(node,node.data.indexOf(text)+text.length);
   },text);
   await page.keyboard.insertText('**');
 }
 await insertAfter('要点：');await insertAfter('提取的位。');
 const edited=source.replace('要点：','要点：**').replace('提取的位。','提取的位。**');
 assert.equal(await field.textContent(),edited);
 await page.keyboard.press('Escape');
 async function check(root){
   const strong=root.locator('strong');
   assert.equal(await strong.count(),1,'两端星号跨过受保护的公式引用和行内公式时应渲染为一个强调范围');
   assert.equal(await strong.locator('.equation-ref').count(),1);
   assert.equal(await root.locator('.equation-ref').count(),2);
   assert.deepEqual(await strong.locator('.math').evaluateAll(nodes=>nodes.map(n=>n.dataset.tex)),["w'",'w_1']);
   assert.equal(await strong.evaluate(el=>el.nextSibling.textContent.startsWith(' 看公式')),true);
   assert.equal((await root.textContent()).includes('**'),false);
   assert.notEqual(await strong.evaluate(el=>getComputedStyle(el).color),await root.evaluate(el=>getComputedStyle(el).color));
 }
 await check(field);
 const point=await field.locator('strong').evaluate(el=>{
   const text=[...el.childNodes].find(n=>n.nodeType===3&&n.data.includes('提取的位'));
   const range=document.createRange(),at=text.data.indexOf('提取的位');
   range.setStart(text,at);range.setEnd(text,at+1);
   const rect=range.getBoundingClientRect();return {x:rect.left+1,y:rect.top+rect.height/2};
 });
 await page.mouse.click(point.x,point.y);
 assert.equal(await field.evaluate(el=>{
   const range=getSelection().getRangeAt(0).cloneRange();range.setStart(el,0);return range.cloneContents().textContent;
 }),edited.slice(0,edited.indexOf('提取的位')),'点击引用和两条公式之后的强调文字应回到该字的源码位置');
 await page.keyboard.press('Escape');
 await page.reload();
 await editFromFooter(page,'bold');
 assert.equal(await field.textContent(),edited,'草稿重开可继续修改原始标记');
 await page.keyboard.press('Control+s');
 await check(reading);
 await page.reload();await check(reading);
 // Some existing revisions store a whole mixed Markdown paragraph in a single string.
 await page.evaluate(edited=>{
   current().turns[0].readingRevisions.at(-1).rows[0].parts=[edited];persist();
 },edited);
 await page.reload();await check(reading);
 if(process.env.TEXEED_REVISION_ARTIFACTS){
   fs.mkdirSync(process.env.TEXEED_REVISION_ARTIFACTS,{recursive:true});
   await reading.screenshot({path:path.join(process.env.TEXEED_REVISION_ARTIFACTS,'edited-strong.png')});
 }
 await reading.locator('strong .equation-ref').click();
 await page.locator('#equation-preview .math').waitFor();
 assert.match(await page.locator('#equation-preview .math').getAttribute('data-tex'),/eq:recover/);
 await page.keyboard.press('Escape');
 await reading.locator('strong .equation-ref').dblclick();
 await page.waitForFunction(()=>{const a=$('bold-eq-1')?.getBoundingClientRect(),r=$('reader').getBoundingClientRect();return a&&a.height&&a.top>=r.top-.65&&a.bottom<=r.bottom+.65;});
}

async function placeAtParagraphEnd(field){
 await field.evaluate(node=>{
   const range=document.createRange();range.selectNodeContents(node);range.collapse(false);
   const selection=getSelection();selection.removeAllRanges();selection.addRange(range);
 });
}

async function checkRevisionFinish(page){
 await page.evaluate(()=>{
   current().turns=[
     {id:'first-edit',question:'整理前一轮',answer:'保留这一轮的草稿。',segments:[]},
     {id:'second-edit',question:'整理后一轮',answer:Array.from({length:48},(_,i)=>
       '第 '+(i+1)+' 段，核对符号、公式和上一步的结果。').join('\n\n'),segments:[]}];
   current().draft='保留未发送的主草稿。';
   renderConversation();persist();
 });
 await page.waitForFunction(()=>!restoring);
 await editFromFooter(page,'first-edit');
 await placeAtParagraphEnd(page.locator('#first-edit .words[contenteditable=true]'));
 await page.keyboard.insertText('尚未完成。');
 const id='second-edit-p26',reading=page.locator('#'+id+' p');
 await reading.evaluate(node=>{
   const reader=$('reader'),box=reader.getBoundingClientRect();
   reader.scrollTop+=node.getBoundingClientRect().top-box.top-box.height/2;
 });
 await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
 await reading.click({button:'right',position:{x:8,y:10}});
 await page.locator('#revise-here').click();
 const field=page.locator('[data-id="'+id+'"] .words'),editor=page.locator('#second-edit .revision-editor');
 assert.equal(await field.evaluate(el=>el===document.activeElement),true);
 const prior=editor.locator('[data-id="second-edit-p25"] .words');
 await prior.click();
 await placeAtParagraphEnd(prior);
 await page.keyboard.insertText('相邻段修订保留。');
 await field.click();
 await placeAtParagraphEnd(field);
 await page.keyboard.insertText('已订正。');
 await page.keyboard.press('Escape');assert.equal(await editor.locator('[contenteditable=true]').count(),0);
 const y=await field.evaluate(node=>node.getBoundingClientRect().y);
 if(process.env.TEXEED_REVISION_ARTIFACTS)
   await page.locator('#reader').screenshot({path:path.join(process.env.TEXEED_REVISION_ARTIFACTS,'shortcut-reader.png')});
 // Losing durable storage must leave the editor and both turns' drafts available for retry.
 await page.evaluate(()=>{window.originalSetItem=Storage.prototype.setItem;Storage.prototype.setItem=()=>{throw new Error('fixture: storage full');};});
 await page.keyboard.press('Control+s');
 assert.equal(await editor.count(),1);assert.match(await editor.locator('.revision-notice').innerText(),/无法保存/);
 assert.equal(await page.evaluate(()=>current().turns[1].readingRevisions?.length||0),0);
 assert.match(await prior.textContent(),/相邻段修订保留/);
 assert.match(await field.textContent(),/已订正/);
 await page.evaluate(()=>{Storage.prototype.setItem=window.originalSetItem;delete window.originalSetItem;});
 await page.keyboard.press('Control+s');assert.equal(await editor.count(),0);
 await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
 const after=await reading.evaluate(node=>node.getBoundingClientRect().y);
 assert(Math.abs(after-y)<=2,'完成整理时正在读的段落移动了 '+(after-y)+' px');
 console.log('Active paragraph displacement after finishing:',(after-y).toFixed(2),'px');
 await page.reload();assert.match(await reading.textContent(),/已订正/);
 assert.match(await page.locator('#second-edit-p25 p').textContent(),/相邻段修订保留/);
 assert.equal(await page.locator('#composer').inputValue(),'保留未发送的主草稿。');
 assert.deepEqual(await page.evaluate(()=>current().turns.map(t=>[t.readingRevisions?.length||0,!!t.readingRevisionDraft])),[[0,true],[1,false]]);
}

async function checkLongTurnViewport(page){
 const size=page.viewportSize();
 await page.setViewportSize({width:740,height:720});
 await page.evaluate(()=>{
   current().turns=Array.from({length:40},(_,i)=>({id:'long-'+i,question:'第 '+i+' 轮',
     answer:'邻近的简短回答。',segments:[]}));
   Object.assign(current().turns[17],{question:'这份整理有什么变化？',
     answer:Array.from({length:70},(_,i)=>'第 '+(i+1)+' 段　这段话用来核对长回答编辑时的阅读位置。').join('\n\n')});
   renderConversation();persist();
 });
 await page.waitForFunction(()=>!restoring);
 const id='long-17-p43',reading=page.locator('#'+id+' p');
 const top=await reading.evaluate(node=>{
   const reader=$('reader');
   reader.scrollTop+=node.getBoundingClientRect().top-reader.getBoundingClientRect().top-150;
   return node.getBoundingClientRect().top;
 });
 await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
 await reading.click({button:'right',position:{x:8,y:10}});
 await page.locator('#revise-here').click();
 const turn=page.locator('#long-17');
 const source=turn.locator('[data-id="'+id+'"] .words');
 const previous=turn.locator('[data-id="long-17-p42"]');
 assert.equal(await source.evaluate(node=>node===document.activeElement),true);
 assert.equal(await turn.locator('[contenteditable=true]').count(),1);
 assert.ok(Math.abs(await source.evaluate(node=>node.parentElement.getBoundingClientRect().top)-top)<=4);
 const neighbor=await previous.elementHandle();
 const previousY=await previous.evaluate(node=>node.getBoundingClientRect().top);
 await source.evaluate(node=>getSelection().collapse(node.firstChild,4));
 await page.keyboard.press('Enter');
 assert.equal(await page.evaluate(()=>document.activeElement.textContent.startsWith(' 段')),true);
 await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
 assert.ok(Math.abs(await previous.evaluate(node=>node.getBoundingClientRect().top)-previousY)<=1,
   'Splitting a visible paragraph moved the preceding paragraph');
 await page.keyboard.press('Backspace');
 assert.equal(await previous.evaluate((node,before)=>node===before,neighbor),true);
 assert.equal(await turn.locator('[contenteditable=true]').count(),1);
 const bottomY=await source.evaluate(node=>{
   const reader=$('reader'),view=reader.getBoundingClientRect(),row=node.getBoundingClientRect();
   reader.scrollTop+=row.bottom-view.bottom+2;
   return reader.scrollTop;
 });
 await source.evaluate(node=>getSelection().collapse(node.firstChild,4));
 await page.keyboard.press('Enter');
 assert.equal(await page.evaluate(()=>document.activeElement.textContent.startsWith(' 段')),true);
 await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
 assert.ok(Math.abs(await page.evaluate(()=>$('reader').scrollTop)-bottomY)<=1,
   'Splitting at the bottom scrolled to the continuation');
 await page.keyboard.press('Backspace');
 await source.evaluate((node,y)=>{$('reader').scrollTop+=node.parentElement.getBoundingClientRect().top-y;},top);
 await placeAtParagraphEnd(source);
 await page.keyboard.insertText('已校对。');
 await page.keyboard.press('Control+s');
 await page.waitForTimeout(250);
 assert.match(await reading.textContent(),/已校对。$/);
 assert.ok(Math.abs(await reading.evaluate(node=>node.getBoundingClientRect().top)-top)<=4);
 await page.setViewportSize(size);
 console.log('PASS long 40-turn revision preserved the adjacent row and saved paragraph position');
}

async function checkCrossTurnRevision(page){
 await page.evaluate(()=>{
   current().turns=[{id:'first-edit',question:'先整理这轮',answer:'甲轮原文。',segments:[]},
     {id:'second-edit',question:'再整理这轮',answer:'乙轮原文。',segments:[]}];
   Object.assign(current(),{draft:'保留未发送的主草稿。',entries:[],prototypeAttachments:[],
     model:defaultModel(),effort:defaultEffort()});
   state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
   renderConversation();persist();
 });
 const first=page.locator('#first-edit .revision-editor .words');
 const second=page.locator('#second-edit .revision-editor .words');
 await editFromFooter(page,'first-edit');
 await placeAtParagraphEnd(first);await page.keyboard.insertText('甲稿。');await page.keyboard.insertText('待');
 await editFromFooter(page,'second-edit');
 await placeAtParagraphEnd(second);await page.keyboard.insertText('乙稿。');await page.keyboard.insertText('末');
 assert.equal(await first.textContent(),'甲轮原文。甲稿。待');
 assert.equal(await page.locator('.revision-editor [contenteditable=true]').count(),1);
 await page.evaluate(()=>renderConversation());
 assert.equal(await second.evaluate(node=>node===document.activeElement),true);
 const ownId=await page.evaluate(()=>{
   const conversation=current();
   const neighbor={id:'revision-neighbor',title:'旁边的会话',draft:'旁边会话的草稿。',turns:[],entries:[],next:1,permission:'完全访问'};
   state.conversations.push(neighbor);openTabs.push(neighbor.id);renderTabs();
   return conversation.id;
 });
 await page.locator('#composer').fill('请简单确认收到这条普通消息。');
 await page.locator('#send').click();
 assert.equal(await page.evaluate(()=>current().turns.length===3&&requests.has(current().id)),true,
   await page.locator('#status').textContent());
 assert.equal(await page.locator('.revision-editor').count(),2);
 const firstPanel=await page.locator('#first-edit .revision-editor').elementHandle();
 const secondPanel=await page.locator('#second-edit .revision-editor').elementHandle();
 assert.equal(await page.locator('.revision-editor [contenteditable=true]').count(),0);
 const neighborTab=page.locator('[data-tab=revision-neighbor]');
 const ownTab=page.locator('[data-tab='+JSON.stringify(ownId)+']');
 await neighborTab.locator('.tab-label').click();
 assert.equal(await neighborTab.evaluate(node=>node===document.activeElement),true);
 assert.equal(await page.locator('#composer').inputValue(),'旁边会话的草稿。');
 await ownTab.locator('.tab-label').click();
 await page.waitForFunction(()=>current().turns.length===3&&!requests.has(current().id));
 assert.equal(await ownTab.evaluate(node=>node===document.activeElement),true);
 assert.equal(await page.locator('.revision-editor').count(),2);
 assert.equal(await page.locator('#first-edit .revision-editor').evaluate((node,previous)=>node===previous,firstPanel),true);
 assert.equal(await page.locator('#second-edit .revision-editor').evaluate((node,previous)=>node===previous,secondPanel),true);
 assert.equal(await first.textContent(),'甲轮原文。甲稿。待');
 assert.equal(await second.textContent(),'乙轮原文。乙稿。末');
 await page.locator('#composer').fill('保留未发送的主草稿。');
 await second.click({position:{x:25,y:8}});
 await page.keyboard.press('Control+z');
 assert.equal(await second.textContent(),'乙轮原文。乙稿。');
 await first.click({position:{x:25,y:8}});
 await page.keyboard.press('Control+z');
 assert.equal(await first.textContent(),'甲轮原文。甲稿。');
 assert.equal(await second.textContent(),'乙轮原文。乙稿。');
 await page.keyboard.press('Escape');
 await page.keyboard.press('Control+s');
 assert.equal(await first.count(),0);
 assert.equal(await second.textContent(),'乙轮原文。乙稿。');
 await second.click();await page.keyboard.press('Control+s');
 assert.deepEqual(await page.evaluate(()=>current().turns.slice(0,2).map(turn=>[turn.readingRevisions?.length,Boolean(turn.readingRevisionDraft)])),[[1,false],[1,false]]);
 await editFromFooter(page,'first-edit');await placeAtParagraphEnd(first);await page.keyboard.insertText('弃');
 await editFromFooter(page,'second-edit');await placeAtParagraphEnd(second);await page.keyboard.insertText('留');
 await first.click({button:'right'});await page.getByRole('menuitem',{name:'取消整理',exact:true}).click();
 assert.equal(await first.count(),0);
 assert.equal(await second.textContent(),'乙轮原文。乙稿。留');
 await page.reload();
 await editFromFooter(page,'second-edit');
 assert.equal(await second.textContent(),'乙轮原文。乙稿。留');
 assert.equal(await page.locator('#composer').inputValue(),'保留未发送的主草稿。');
 console.log('PASS independent editors, send, tab return, focused undo/save, one-turn cancel and draft recovery');
}

async function checkCaretBlink(page,editor,dir){
 const indicator=editor.locator('.revision-caret');
 const cycle=await indicator.evaluate(async caret=>{
   const animation=caret.getAnimations()[0];
   if(!animation)throw new Error('Focused paragraph has no caret animation');
   const duration=animation.effect.getTiming().duration;
   const edges=[];let previous;
   const start=performance.now();
   do{
     await new Promise(requestAnimationFrame);
     const time=animation.currentTime;
     const visible=getComputedStyle(caret).opacity==='1';
     if(visible!==previous){edges.push({time,visible});previous=visible;}
   }while(edges.length<6&&performance.now()-start<4000);
   return {duration,edges};
 });
 assert.equal(cycle.duration,500);
 assert(cycle.edges.length>=5,'Fewer than two complete caret blinks observed');
 for(const {time,visible} of cycle.edges.slice(1)){
   const phase=time%500;
   if(Math.min(phase,Math.abs(phase-250),500-phase)>1)
     assert.equal(visible,phase<250,'Rendered opacity should change with each 250 ms half-cycle');
 }
 await page.emulateMedia({reducedMotion:'no-preference'});
 assert.equal(await indicator.evaluate(el=>el.getAnimations()[0].effect.getTiming().duration),500);
 // Inspect opposite phases of that same animation without racing a screenshot against the next frame.
 const setPhase=async time=>indicator.evaluate((caret,time)=>{
   const animation=caret.getAnimations()[0];animation.pause();animation.currentTime=time;
   return Number(getComputedStyle(caret).opacity);
 },time);
 for(const [time,expected] of [[0,1],[249,1],[250,0],[499,0],[500,1]])
   assert.equal(await setPhase(time),expected,'Unexpected caret opacity at '+time+' ms');
 assert.equal(await setPhase(125),1);
 if(dir)await editor.screenshot({path:path.join(dir,'focused-paragraph.png')});
 const bright=await indicator.screenshot();
 assert.equal(await setPhase(375),0);
 if(dir)await editor.screenshot({path:path.join(dir,'caret-off.png')});
 const dark=await indicator.screenshot();
 assert(!bright.equals(dark),'Painted caret pixels should change between bright and dark phases');
 await page.keyboard.press('ArrowLeft');
 await page.waitForFunction(()=>getComputedStyle(document.querySelector('#focus .revision-caret')).opacity==='1');
 assert.equal(await setPhase(375),0);
 await page.keyboard.insertText('再');
 await page.waitForFunction(()=>getComputedStyle(document.querySelector('#focus .revision-caret')).opacity==='1');
 await page.keyboard.press('Backspace');
 await page.keyboard.press('Shift+ArrowRight');
 await indicator.waitFor({state:'hidden'});
 assert.equal(await indicator.evaluate(caret=>caret.getAnimations().length),0);
 await page.keyboard.press('ArrowLeft');
 await indicator.waitFor({state:'visible'});
 const ime=await page.context().newCDPSession(page);
 try{
   await ime.send('Input.imeSetComposition',{text:'校',selectionStart:1,selectionEnd:1});
   await indicator.waitFor({state:'hidden'});
   await ime.send('Input.imeSetComposition',{text:'',selectionStart:0,selectionEnd:0});
   await indicator.waitFor({state:'visible'});
 }finally{await ime.detach();}
 console.log('Caret half-cycle transitions (ms):',cycle.edges.slice(1).map(x=>Math.round(x.time)));
}

(async()=>{
 const browser=await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});
 try{
  const page=await browser.newPage({viewport:{width:1250,height:900}});
  page.setDefaultTimeout(5500);
  const errors=[];page.on('pageerror',e=>{errors.push(e.message);console.error(e.message);});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  if(process.argv.includes('--cross-turn')){await checkCrossTurnRevision(page);return;}
  if(process.argv.includes("--long-viewport")){await checkLongTurnViewport(page);return;}
  await require('./annotation-revision-browser.cjs')(page);
  await require('./table-revision-browser.cjs')(page);
  await require('./turn-decision-browser.cjs')(page);
  await checkEditedStrong(page);
  await checkRevisionFinish(page);
  await checkLongTurnViewport(page);
  await checkCrossTurnRevision(page);
  const original='# 密钥恢复\n\n先算接收值，再核对。\n\n## 进一步计算\n\n复查结论。\n\n行内 $x+1$ 仍在。\n\n$$w=x+1$$\n\n| 输入 | 输出 |\n| --- | --- |\n| 1 | 2 |';
  await page.evaluate(original=>{
    const c=current();c.turns=[{id:'up',answer:original,question:'如何恢复密钥？',segments:[],reviewDraft:{blocks:{},comments:[],oldComments:{preserve:true}}},{id:'follow',question:'何时核对？',answer:'保留原注。',segments:[],annotations:[{id:'q1',block:'up-p1',quote:'接收值',endTextOffset:5}]}];
    c.draft='我的未发草稿';c.entries=[];
    state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
    renderConversation();persist();
  },original);
  async function editAt(target){
    await target.scrollIntoViewIfNeeded();await page.waitForFunction(()=>!restoring);
    await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
    await target.click({button:'right'});await page.getByRole('menuitem',{name:'整理这一段',exact:true}).click();
  }
  const row=id=>page.locator('.revision-row[data-id="'+id+'"] .words');
  const save=()=>page.keyboard.press('Control+s');
  async function actionAt(target,label){
    await target.click({button:'right'});await page.getByRole('menuitem',{name:label,exact:true}).click();
  }
  async function readingAction(id,label){
    const paragraph=page.locator('#'+id+' .answer .passage-body').first();
    await paragraph.scrollIntoViewIfNeeded();
    await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
    await paragraph.click({button:'right'});
    await page.getByRole('menuitem',{name:label,exact:true}).click();
  }
  async function caret(locator,side,selectAll=false){await locator.evaluate((el,{side,selectAll})=>{
    el.focus({preventScroll:true});const range=document.createRange();range.selectNodeContents(el);if(!selectAll)range.collapse(side==='start');
    const s=getSelection();s.removeAllRanges();s.addRange(range);
  },{side,selectAll});}
  // Start a branch using the ordinary context menu and come back.
  const source=page.locator('#up-p1 p');
  await page.evaluate(()=>document.fonts.ready);
  await source.scrollIntoViewIfNeeded();
  await source.evaluate(el=>{const n=el.firstChild,r=document.createRange();r.setStart(n,0);r.setEnd(n,2);const s=getSelection();s.removeAllRanges();s.addRange(r);const b=r.getBoundingClientRect();el.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:b.x+1,clientY:b.y+1}));});
  await page.locator('#branch-conversation').click();const child=await page.evaluate(()=>current().id);
  await page.locator('#branch-origin-return').click();assert.equal(await source.locator('.same-turn-link').count(),2);
  const baseSnapshot=await page.evaluate(()=>structuredClone(state.conversations.at(-1).inheritedContext));
  await editAt(source);
  const first=row('up-p1');
  assert.equal(await first.evaluate(el=>el===document.activeElement),true);
  assert.equal(await page.locator('.revision-toolbar,.revision-editor select,.revision-editor > button').count(),0);
  assert.equal(await page.locator('.revision-editor').evaluate(el=>el.firstElementChild===el.querySelector('.revision-body')),true,'整理模式应直接从正文开始');
  assert.equal(await first.locator('[contenteditable=false]').count(),2);
  await first.evaluate(el=>{const ref=el.querySelector('[data-open-child]');el.focus();const r=document.createRange();r.setStartAfter(ref);r.collapse(true);const s=getSelection();s.removeAllRanges();s.addRange(r);});
  await page.keyboard.insertText('顺序');assert.match(await first.innerText(),/顺序/);
  const protectedOrder=()=>page.locator('.revision-editor').locator('[data-reference],[data-revision-ref]')
    .evaluateAll(nodes=>nodes.map(node=>node.dataset.reference??node.dataset.revisionRef));
  const adjacentDraft=await first.textContent(),adjacentLinks=await protectedOrder();
  await page.keyboard.press('Enter');
  assert.deepEqual(await protectedOrder(),adjacentLinks);
  await page.keyboard.press('Control+z');
  assert.equal(await first.textContent(),adjacentDraft);
  assert.deepEqual(await protectedOrder(),adjacentLinks);
  assert.equal(await first.evaluate(node=>node===document.activeElement),true);
  await caret(first,'start',true);await page.keyboard.insertText('承接段。');
  await caret(row('up-p2'),'start');await page.keyboard.press('ArrowLeft');
  assert.equal(await first.evaluate(node=>{
    const range=getSelection().getRangeAt(0).cloneRange();range.setStart(node,0);
    return node===document.activeElement&&range.toString()==='承接段。';
  }),true,'向左跨段应停在末尾的追问引用之前');
  await page.keyboard.press('Control+z');
  assert.equal(await first.textContent(),adjacentDraft);
  await caret(first,'start',true);
  const ime=await page.context().newCDPSession(page);await ime.send('Input.imeSetComposition',{text:'zheng',selectionStart:5,selectionEnd:5});
  await ime.send('Input.insertText',{text:'整句重写'});await ime.detach();
  assert.equal(await first.locator('[contenteditable=false]').count(),2);assert.match(await first.textContent(),/整句重写/);
  await page.keyboard.press('Control+z');assert.match(await first.textContent(),/顺序/);
  await caret(first,'start',true);await page.keyboard.press('Backspace');
  assert.equal(await row('up-p0').locator('.same-turn-link').count(),2);
  assert.equal(await first.count(),0);
  await page.keyboard.press('Control+z');assert.equal(await first.locator('.same-turn-link').count(),2);
  await caret(first,'start',true);await page.keyboard.press('Backspace');
  await caret(row('up-p0'),'end');await page.keyboard.press('Enter');await page.keyboard.insertText('恢复条件');
  const newId=await page.evaluate(()=>document.activeElement.closest('.revision-row').dataset.id);
  await row(newId).click({button:'right'});
  const revisionMenu=page.locator('.revision-menu:not(.revision-submenu,.locked)');
  const kind=revisionMenu.getByRole('menuitem',{name:'段落类型',exact:true});
  assert.ok(Math.abs((await revisionMenu.boundingBox()).width-137.06)<.1);
  await page.keyboard.press('ArrowDown');
  assert.equal(await kind.evaluate(el=>el===document.activeElement),true);
  await page.keyboard.press('ArrowRight');
  const childMenu=page.locator('.revision-submenu');
  const childBox=await childMenu.boundingBox(),parentRow=await kind.boundingBox();
  assert.ok(childBox&&Math.abs(childBox.width-128.59)<.1&&Math.abs(childBox.height-184.68)<.2);
  assert.ok(Math.abs(childBox.x-(parentRow.x+parentRow.width-1))<.1);
  assert.equal(await childMenu.getByRole('menuitemradio',{name:'正文',exact:true}).getAttribute('aria-checked'),'true');
  await page.keyboard.press('ArrowLeft');assert.equal(await childMenu.count(),0);
  assert.equal(await kind.evaluate(el=>el===document.activeElement),true);
  await page.keyboard.press('ArrowRight');
  await childMenu.getByRole('menuitemradio',{name:'2 级标题',exact:true}).click();
  const editedHeading=page.locator('.revision-row[data-id="'+newId+'"] .revision-number');
  assert.equal(await editedHeading.textContent(),'## ');
  assert.equal(await row(newId).textContent(),'恢复条件','标题层级标记由界面绘制，独立于可编辑正文');
  await page.keyboard.press('Escape');
  assert.equal(await editedHeading.textContent(),'[1:1.1] ');
  await caret(row(newId),'end');await page.keyboard.press('Shift+Enter');await page.keyboard.insertText('按提示恢复。');
  await caret(row('up-p3'),'start');await page.keyboard.press('Backspace');
  assert.equal(await row('up-p3').count(),0);
  // Reversibility for whole-paragraph selection. Inline source can be deleted; display math is locked.
  for(const [target,height] of [[row('up-p5'),77],[row('up-p6'),95.375]]){
    await target.scrollIntoViewIfNeeded();
    const box=await target.boundingBox();
    const locked=page.locator('.revision-menu.locked');
    await page.mouse.move(box.x+box.width/2,box.y+box.height/2);
    await page.mouse.down({button:'right'});
    assert.equal(await locked.count(),0);
    assert.equal(await target.evaluate(el=>{
      const object=el.querySelector('table,.equation > .math'),selection=getSelection();
      return selection.rangeCount>0&&!selection.isCollapsed&&selection.getRangeAt(0).intersectsNode(object);
    }),true);
    await page.mouse.up({button:'right'});
    assert.ok(Math.abs((await locked.boundingBox()).height-height)<.25);
    assert.equal(await locked.getByRole('menuitem',{name:'剪切(T)',exact:true}).isDisabled(),true);
    assert.equal(await locked.getByRole('menuitem',{name:'复制(C)',exact:true}).isEnabled(),true);
    assert.equal(await locked.getByRole('menuitem',{name:'粘贴(P)',exact:true}).isDisabled(),true);
    await page.keyboard.press('Escape');
    assert.equal(await locked.count(),0);
  }
  await row('up-p0').click({button:'right'});
  assert.equal(await revisionMenu.getByRole('menuitem',{name:'选择段落',exact:true}).isEnabled(),true);
  await page.keyboard.press('Escape');
  await actionAt(row('up-p0'),'选择段落');
  await page.locator('.revision-row[data-id="up-p0"]').click({button:'right'});
  assert.equal(await revisionMenu.getByRole('menuitem',{name:'删除所选 0 段',exact:true}).isDisabled(),true);
  await page.keyboard.press('Escape');
  await page.locator('.revision-row[data-id="up-p0"]').click();await page.locator('.revision-row[data-id="up-p4"]').click();
  await actionAt(page.locator('.revision-row[data-id="up-p4"]'),'删除所选 2 段');
  assert.equal(await page.locator('.revision-editor .same-turn-link').count(),2);
  assert.equal(await page.locator('.revision-editor .math').count(),1);
  assert.equal(await row('up-p4').count(),0);
  await page.keyboard.press('Control+z');
  assert.equal(await row('up-p4').locator('.math').getAttribute('data-tex'),'x+1');
  await row('up-p4').focus();
  assert.match(await row('up-p4').textContent(),/\$x\+1\$/);
  const dir=process.env.TEXEED_REVISION_ARTIFACTS;if(dir){fs.mkdirSync(dir,{recursive:true});await page.locator('.revision-editor').screenshot({path:path.join(dir,'editing.png')});}
  await save();
  assert.equal(await page.locator('#up .answer table').count(),1);
  assert.equal(await page.locator('#up .answer .math').count(),2);
  assert.equal(await page.locator('#up-p0 .same-turn-link').count(),2);
  assert.equal(await page.evaluate(()=>current().turns[0].readingRevisions[0].author),'用户');
  assert.equal(await page.evaluate(()=>current().turns[0].answer),original);
  await page.reload();await page.waitForSelector('#up-p0 .same-turn-link');
  assert.equal(await page.locator('#composer').inputValue(),'我的未发草稿');
  assert.equal(await page.locator('#up-p0 .same-turn-link').count(),2);
  await page.locator('#thread [data-open-child="'+child+'"]').click();await page.locator('#branch-origin-return').click();
  assert.equal(await page.locator('#up-p0 .same-turn-link').count(),2);
  assert.deepEqual(await page.evaluate(()=>state.conversations.at(-1).inheritedContext),baseSnapshot);
  const sendPrefilledRevision=async text=>{
    const editor=page.locator('#composer'),prior=await editor.inputValue();
    const target=prior.match(/^请改写第 [0-9]+ 轮：/u)?.[0];assert(target,'menu prefixes the main draft');
    await editor.fill(target+text);await page.locator('#send').click();
  };
  await readingAction('up','请 AI 改这一轮');
  const dialog=page.getByRole('dialog',{name:'AI 改稿 · 原型模拟'});
  assert.equal(await page.locator('#composer').inputValue(),'请改写第 1 轮：我的未发草稿');
  await sendPrefilledRevision('帮我把结论写具体');
  const decision=page.locator('.decision-question');
  const confirm=decision.locator('xpath=ancestor::article[1]').getByRole('button',{name:'确认并继续',exact:true});
  assert.match(await decision.textContent(),/原句/);
  await decision.locator('textarea').fill('按提示恢复。');await confirm.click();
  await page.locator('#thread .thinking-dot').waitFor();
  await page.reload();
  await decision.filter({hasText:/什么文字/}).waitFor();
  assert.match(await decision.textContent(),/什么文字/);
  assert.equal(await page.locator('#thread .thinking-dot').count(),1);
  assert.match(await page.locator('.decision-record').innerText(),/按提示恢复。/);
  await decision.locator('textarea').fill('核对提示后恢复密钥。');await confirm.click();
  await page.locator('#thread .thinking-dot').waitFor({state:'detached'});
  assert.match(await page.locator('#up .answer').innerText(),/核对提示后恢复密钥/);
  assert.deepEqual(await page.evaluate(()=>current().turns[0].readingRevisions.map(v=>v.author)),['用户','AI']);
  await readingAction('up','编辑历史');
  const versions=page.getByRole('dialog',{name:'本轮版本历史'});
  await chooseHistoryVersion(versions,'0');assert.match(await versions.locator('article').innerText(),/先算接收值/);
  await chooseHistoryVersion(versions,'1');assert.match(await versions.locator('article').innerText(),/按提示恢复/);
  await chooseHistoryVersion(versions,'2');assert.match(await versions.locator('article').innerText(),/核对提示后恢复密钥/);
  assert.equal(await page.evaluate(()=>current().turns[0].reviewDraft.oldComments.preserve),true);
  if(dir)await versions.screenshot({path:path.join(dir,'history.png')});
  await versions.getByRole('button',{name:'关闭'}).click();await versions.waitFor({state:'detached'});
  await page.locator('#thread [data-open-child="'+child+'"]').click();await page.locator('#composer').fill('请继续这处追问');await page.locator('#send').click();
  await page.locator('#branch-upstream').click();
  assert.match(await page.locator('#up .answer').innerText(),/核对提示后恢复密钥/);
  assert.deepEqual(await page.evaluate(()=>state.conversations.find(c=>c.branchSource).inheritedContext),baseSnapshot);
  await page.evaluate(()=>{
    const c=current();c.turns.push({id:'edges',question:'边界输入',answer:'# 第一节\n相邻正文\n## 子节\n\n中段文字\n\n末段文字',segments:[]});renderTurns();
  });
  await editAt(page.locator('#edges-p0 h2'));
  const edgeEditor=page.locator('#edges .revision-editor'),words=edgeEditor.locator('.words');
  assert.equal(await page.evaluate(()=>document.activeElement.textContent),'子节','同一 Markdown 块中右键子标题应编辑该小段');
  assert.equal(await words.count(),5,'相邻 Markdown 标题与段落均可整理');
  await caret(words.first(),'start');await page.keyboard.press('Enter');
  await caret(words.first(),'start');await page.keyboard.press('Backspace');assert.equal(await words.count(),6,'首空段 Backspace 保留');
  await page.keyboard.press('Delete');assert.equal(await words.count(),5);assert.equal(await page.evaluate(()=>document.activeElement.textContent),'第一节');
  await caret(words.last(),'end');await page.keyboard.press('Enter');await page.keyboard.press('Delete');assert.equal(await words.count(),6,'尾空段 Delete 保留');
  await page.keyboard.press('Backspace');assert.equal(await words.count(),5);assert.equal(await page.evaluate(()=>document.activeElement.textContent),'末段文字');
  await caret(words.nth(1),'end');await page.keyboard.press('Enter');await page.keyboard.press('Delete');
  assert.equal(await page.evaluate(()=>document.activeElement.textContent),'子节');
  await caret(words.nth(1),'end');await page.keyboard.press('Delete');assert.equal(await words.count(),4);
  assert.equal(await page.evaluate(()=>document.activeElement.textContent),'相邻正文子节');
  assert.equal(await page.evaluate(()=>getSelection().anchorOffset),'相邻正文'.length,'合并后光标停在接缝');
  await caret(words.last(),'end');await page.keyboard.insertText('新增草稿');await page.keyboard.press('Control+s');
  assert.equal(await edgeEditor.count(),0,'Ctrl+S 应完成整理并恢复阅读');
  assert.deepEqual(await page.evaluate(()=>[current().turns.at(-1).readingRevisions.map(v=>v.author),current().turns.at(-1).readingRevisionDraft]),[['用户'],undefined]);
  await page.reload();await editFromFooter(page,'edges');assert.match(await words.last().textContent(),/新增草稿/);
  await save();
  assert.equal(await page.evaluate(()=>current().turns.at(-1).readingRevisions.length),1,'未改动时完成整理不重复写入');
  await editFromFooter(page,'edges');await caret(words.last(),'end');await page.keyboard.insertText('放弃改动');
  await actionAt(words.last(),'取消整理');assert.equal(await edgeEditor.count(),0);assert.doesNotMatch(await page.locator('#edges .answer').innerText(),/放弃改动/);
  assert.equal(await page.evaluate(()=>current().turns.at(-1).readingRevisionDraft),undefined);
  if(dir)await page.locator('#edges').screenshot({path:path.join(dir,'reading.png')});
  await page.evaluate(()=>{
    current().turns.push({id:'tex-edit',question:'如何校验行内公式？',
      answer:'计算 $x+1$，再核对 \\(y-2\\)。\n\n并且依照公式 \\eqref{editable-eq} 处理；参考编号 \\ref{editable-eq}。\n\n$$w=x+1\\label{editable-eq}\\tag{1234567890123456789012345678901234567890}$$\n\n|甲|乙|\n|---|---|\n|1|2|',segments:[]});
    renderTurns();
  });
  const editTex=()=>editFromFooter(page,'tex-edit');
  const measureCompiles=()=>page.evaluate(()=>{
    const compile=window.originalCompileRevisionFormula??=window.compileRevisionFormula;
    window.validationCalls=[];
    window.compileRevisionFormula=tex=>{window.validationCalls.push(tex);return compile(tex);};
  });
  const formula=row('tex-edit-p0');
  await editTex();
  assert.match(await formula.textContent(),/\$x\+1\$.*\\\(y-2\\\)/, 'Original inline delimiters are preserved in the editor');
  assert.equal(await formula.locator('.math').count(),0);
  await row('tex-edit-p1').focus();
  assert.equal(await formula.locator('.math').count(),2,'离开段落后两种 TeX 定界符都恢复排版');
  const refs=row('tex-edit-p1').locator('.revision-equation-ref');
  assert.equal(await refs.count(),2);
  assert.deepEqual(await refs.allTextContents(),['\\eqref{editable-eq}','\\ref{editable-eq}']);
  assert.equal(await page.locator('#tex-edit .revision-editor .equation-number').textContent(),'(1234567890123456789012345678901234567890)');
  assert.equal(await refs.first().getAttribute('contenteditable'),'false');
  const wrapped=await refs.first().evaluate(node=>{
    const words=node.closest('.words');words.style.width='92px';
    const range=document.createRange();range.selectNodeContents(node);
    return {lines:new Set([...range.getClientRects()].map(rect=>rect.top)).size,align:getComputedStyle(node).verticalAlign};
  });
  assert(wrapped.lines>1 && wrapped.align==='baseline','The reference wraps and shares the text baseline');
  if(dir)await page.locator('#tex-edit .revision-editor').screenshot({path:path.join(dir,'inline-source.png')});
  await caret(row('tex-edit-p1'),'start',true);await page.keyboard.insertText('保留两个引用。');
  assert.equal(await refs.count(),2,'Deleting across references must retain both protected tokens');
  await measureCompiles();
  await formula.focus();await formula.fill('计算 $x+2$，再核对 \\(y-2\\)。');await save();
  assert.deepEqual(await page.evaluate(()=>window.validationCalls),['x+2'],'A valid edit is compiled once; the untouched expression is reused');
  assert.match(await page.locator('#tex-edit-p0 .math').first().getAttribute('data-tex'),/^x\+2$/);
  assert.equal(await page.locator('#tex-edit .equation-ref').count(),2);
  assert.equal(await page.locator('#tex-edit .equation-ref').first().textContent(),'(1234567890123456789012345678901234567890)');
  assert.equal(await page.locator('#tex-edit .answer table').count(),1);
  await editTex();await measureCompiles();
  await formula.fill('计算 $\\frca{1}{2}$，再核对 \\(y-2\\)。');await save();
  assert.deepEqual(await page.evaluate(()=>window.validationCalls),['\\frca{1}{2}','\\frac{1}{2}'],
    'The simulated repair candidate is compiled only after the initial expression fails');
  assert.match(await page.locator('#status').textContent(),/AI 模拟修正后重新通过校验/);
  assert.equal(await page.locator('#tex-edit-p0 .math').first().getAttribute('data-tex'),'\\frac{1}{2}');
  await editTex();await measureCompiles();
  await formula.fill('换成 $\\unknownPrototypeMacro{x}$。');await save();
  assert.deepEqual(await page.evaluate(()=>window.validationCalls),['\\unknownPrototypeMacro{x}']);
  assert.match(await page.locator('#tex-edit .revision-notice').textContent(),/KaTeX 校验.*未能修复/);
  assert.equal(await page.evaluate(()=>current().turns.at(-1).readingRevisions.length),2);
  await page.reload();await editTex();
  assert.match(await formula.textContent(),/\\unknownPrototypeMacro/,'A failed formula remains in the draft after reloading');
  await formula.fill('缺少 $x 的结束符。');await save();
  assert.match(await page.locator('#tex-edit .revision-notice').textContent(),/结束定界符缺失/);
  await formula.fill('恢复为 $z^2$。');await save();
  assert.equal(await page.locator('#tex-edit-p0 .math').getAttribute('data-tex'),'z^2');
  assert.equal(await page.locator('#tex-edit .equation-ref').count(),2);
  if(dir)await page.locator('#tex-edit .answer').screenshot({path:path.join(dir,'inline-rendered.png')});
  await page.evaluate(()=>{
    current().turns.push({id:'focus',question:'怎样检查每一段的计算？',segments:[],
      answer:'# 校验步骤\n\n先计算 $x_1$，再核对**符号**。\n\n从 $x_2$ 开始，然后检查**下标**。\n\n结束时确认 $x_3$。'});
    renderTurns();
  });
  await page.emulateMedia({reducedMotion:'reduce'});
  await editAt(page.locator('#focus-p2 p'));
  const editor=page.locator('#focus .revision-editor'),fields=editor.locator('.words[contenteditable=true]');
  async function onlySource(id){
    assert.deepEqual(await fields.evaluateAll(nodes=>nodes.map(node=>[node.parentElement.dataset.id,node===document.activeElement])),[[id,true]]);
  }
  await onlySource('focus-p2');
  assert.equal(await row('focus-p2').textContent(),'从 $x_2$ 开始，然后检查**下标**。');
  assert.equal(await row('focus-p1').locator('strong').innerText(),'符号');
  await caret(row('focus-p2'),'start');await page.keyboard.press('ArrowLeft');await onlySource('focus-p1');
  await page.keyboard.press('ArrowRight');await onlySource('focus-p2');
  await page.keyboard.press('Backspace');await onlySource('focus-p1');
  await page.keyboard.press('Control+z');await onlySource('focus-p2');
  assert.equal(await page.evaluate(()=>getSelection().anchorOffset),0,'撤销段首合并应回到原来段首');
  // Even a browser edit that empties the source node must activate the new caret owner.
  await caret(row('focus-p2'),'start',true);await page.keyboard.press('Backspace');
  await onlySource('focus-p1');
  assert.equal(await page.evaluate(()=>getSelection().anchorOffset),'先计算 $x_1$，再核对**符号**。'.length);
  await page.keyboard.press('Control+z');await onlySource('focus-p2');
  assert.equal(await page.evaluate(()=>getSelection().toString()),'从 $x_2$ 开始，然后检查**下标**。','撤销应恢复被删段落的选区');
  await page.keyboard.press('Backspace');await onlySource('focus-p1');
  await page.keyboard.insertText('已核对。');
  await page.keyboard.press('Escape');assert.equal(await fields.count(),0);
  assert.equal(await row('focus-p1').locator('strong').innerText(),'符号');
  assert.equal(await row('focus-p1').locator('.math').getAttribute('data-tex'),'x_1');
  // The pending edit also survives a reload without using the finish shortcut.
  await page.waitForFunction(()=>JSON.parse(localStorage.getItem(JSON.parse(localStorage.getItem(KEY)).conversations.find(c=>c.id===current().id).bodyKey)).turns.at(-1).readingRevisionDraft?.rows[1].parts.includes('先计算 $x_1$，再核对**符号**。已核对。'));
  assert.deepEqual(await page.evaluate(()=>{
    const turn=JSON.parse(localStorage.getItem(JSON.parse(localStorage.getItem(KEY)).conversations.find(c=>c.id===current().id).bodyKey)).turns.at(-1);
    return [turn.readingRevisions?.length||0,turn.readingRevisionDraft.rows.map(r=>r.id),turn.readingRevisionDraft.rows[1].parts];
  }),[0,['focus-p0','focus-p1','focus-p3'],['先计算 $x_1$，再核对**符号**。已核对。']]);
  const point=await row('focus-p1').locator('strong').evaluate(el=>{
    const r=document.createRange();r.setStart(el.firstChild,1);r.setEnd(el.firstChild,2);const box=r.getBoundingClientRect();
    return {x:box.left+1,y:box.top+box.height/2};
  });
  await page.mouse.click(point.x,point.y);
  await onlySource('focus-p1');
  assert.equal(await page.evaluate(()=>getSelection().anchorOffset),'先计算 $x_1$，再核对**符'.length,'点击强调字应映射到该字的源码偏移');
  await page.evaluate(()=>renderTurns());await onlySource('focus-p1');
  assert.equal(await page.evaluate(()=>getSelection().anchorOffset),'先计算 $x_1$，再核对**符'.length,'同会话更新不应抢走编辑段的光标');
  await page.waitForFunction(()=>document.querySelector('#focus .revision-caret')?.getBoundingClientRect().width===3);
  const geometry=await editor.locator('.revision-caret').evaluate(el=>{
    const caret=el.getBoundingClientRect(),range=getSelection().getRangeAt(0).getBoundingClientRect();
    return {x:Math.abs(caret.x-range.x),mid:Math.abs((caret.top+caret.bottom-range.top-range.bottom)/2),color:getComputedStyle(el).backgroundColor};
  });
  assert(geometry.x<1&&geometry.mid<1&&geometry.color==='rgb(98, 229, 255)',JSON.stringify(geometry));
  await checkCaretBlink(page,editor,dir);
  await page.locator('#composer').click();assert.equal(await fields.count(),0);
  for(const shortcut of ['Control+s','Meta+s']){
    await page.keyboard.press(shortcut);
    assert.deepEqual(await page.evaluate(()=>{
      const turn=current().turns.at(-1);
      return [turn.readingRevisions?.length||0,turn.readingRevisionDraft.rows[1].parts];
    }),[0,['先计算 $x_1$，再核对**符号**。已核对。']],`主输入框里的 ${shortcut} 保留整理草稿`);
  }
  await page.evaluate(()=>renderTurns());assert.equal(await fields.count(),0);
  assert.equal(await page.evaluate(()=>document.activeElement.id),'composer');
  assert.equal(await editor.locator('.revision-caret').count(),0);assert.equal(await editor.locator('.math').count(),2);
  await page.reload();await editFromFooter(page,'focus');
  assert.match(await row('focus-p1').textContent(),/已核对/);
  await page.keyboard.press('Meta+s');
  assert.deepEqual(await page.evaluate(()=>current().turns.at(-1).readingRevisions.map(v=>v.author)),['用户']);
  assert(await page.locator('main.app').evaluate(app=>document.activeElement===app),'完成整理后将焦点交回工作区');
  await page.evaluate(()=>{
    current().turns=[
      {id:'source-math',question:'定义',answer:'先计算。\n\n$$w=x\\label{eq:old}$$\n\n参见公式 \\eqref{eq:old}。',segments:[]},
      {id:'uses-math',question:'复用',answer:'使用公式 \\eqref{1:eq:old}。',segments:[]},
      {id:'unrelated',question:'其他',answer:'无关。',segments:[]}];
    current().permission='完全访问';
    state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];
    renderConversation();persist();
  });
  const startAi=()=>readingAction('source-math','请 AI 改这一轮');
  await startAi();
  await sendPrefilledRevision('把「$$w=x\\label{eq:old}$$」改为「$$\n\\begin{aligned}a&=b\\\\c&=d\\end{aligned}\\label{eq:new}\n$$」');
  assert.equal(await dialog.count(),0,'完全访问直接保存');
  assert.equal(await page.locator('#source-math .equation .katex').count(),1);
  const sources=()=>page.evaluate(()=>current().turns.map(t=>window.turnRevision.snapshot(t)));
  assert.match((await sources())[0],/\\eqref\{eq:new\}/);
  assert.match((await sources())[1],/\\eqref\{1:eq:new\}/);
  assert.deepEqual(await page.evaluate(()=>current().turns.slice(0,3).map(t=>t.readingRevisions?.length??0)),[1,1,0]);
  await editFromFooter(page,'uses-math');
  await page.keyboard.press('Escape');
  assert.match(await page.locator('#uses-math .revision-editor .equation-ref').textContent(),/1:1/);
  await save();
  await page.locator('#permission').selectOption('执行前询问');
  const askToReplace=async()=>{
    await startAi();
    await sendPrefilledRevision('把「先计算。」改为「先计算 $w_1$，见公式 \\eqref{eq:new}。」');
  };
  const approval=page.getByRole('dialog',{name:'允许修改会话正文？'});
  await askToReplace();await approval.getByRole('button',{name:'拒绝'}).click();
  assert.doesNotMatch((await sources())[0],/\$w_1\$/);
  await askToReplace();await approval.getByRole('button',{name:'同意修改'}).click();
  assert.equal(await page.locator('#source-math .math[data-display=false] .katex').count(),1);
  await page.reload();
  assert.match((await sources())[0],/\$w_1\$/);
  assert.deepEqual(await page.evaluate(()=>current().turns.slice(0,3).map(t=>t.readingRevisions?.length??0)),[2,1,0]);
  await page.locator('#permission').selectOption('完全访问');
  await startAi();
  await sendPrefilledRevision('把「\\label{eq:new}」改为「\\tag{17}\\label{eq:new}」');
  const cross=page.locator('#uses-math .equation-ref');
  assert.match(await cross.textContent(),/1:17/);
  await cross.click();
  assert.match(await page.locator('#equation-preview .math').getAttribute('data-tex'),/\\tag\{17\}/);
  assert.equal(await page.locator('#equation-preview .katex').count(),1);
  assert.deepEqual(await page.evaluate(()=>current().turns.slice(0,3).map(t=>t.readingRevisions?.length??0)),[3,1,0],
    '重排后仅刷新可见跨轮编号和预览，不必写入引用轮');
  await page.evaluate(()=>{
    newConversation();
    state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];
    current().turns=[
      {id:'original',question:'原题',answer:'原句。',segments:[]},
      {id:'discussion',question:'第 1 轮那句可以怎样改？',answer:'可以把「原句」改为「简明的 $x$」',segments:[]}
    ];
    current().permission='完全访问';renderConversation();persist();
  });
  const command=async text=>{await page.locator('#composer').fill(text);await page.locator('#send').click();};
  await command('你倒是写过去啊');
  assert.equal(await page.locator('#original .math .katex').count(),1,await page.evaluate(()=>JSON.stringify({
    status:$('status').textContent,feedback:document.querySelector('.revision-feedback')?.textContent,
    draft:current().draft,questions:current().turns.map(t=>t.question),answer:window.turnRevision.snapshot(current().turns[0])})));
  assert.equal((await sources())[0],'简明的 $x$。');
  assert.equal(await page.locator('#composer').inputValue(),'');
  assert.equal(await page.evaluate(()=>current().turns.at(-1).question),'你倒是写过去啊');
  await page.locator('#permission').selectOption('执行前询问');
  await command('请改写第 1 轮，把「简明」改为「准确」');
  await approval.getByRole('button',{name:'拒绝'}).click();
  assert.equal((await sources())[0],'简明的 $x$。');
  await command('请改写第 1 轮，把「简明」改为「准确」');
  await approval.getByRole('button',{name:'同意修改'}).click();
  await page.reload();
  assert.equal((await sources())[0],'准确的 $x$。');
  await page.locator('#permission').selectOption('只读');
  await command('请改写第 1 轮，把「准确」改为「精确」');
  assert.equal(await dialog.count(),0);
  assert.equal((await sources())[0],'准确的 $x$。');
  assert.deepEqual(errors,[]);
  console.log('PASS 原位整理、标题编号、跨段合并、撤销、受保护的公式表格和多个引用、最新稿回源、草稿与历史恢复、跨轮模拟 AI 改稿');
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
