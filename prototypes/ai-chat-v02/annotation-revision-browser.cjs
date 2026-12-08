'use strict';
const {picker}=require('./history-picker-test.cjs');
const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path');

module.exports=async function checkAnnotationRevision(page){
 const dialog=page.getByRole('dialog',{name:'AI 改稿 · 原型模拟'});
 const decision=page.locator('.decision-question'),confirm=decision.locator('xpath=ancestor::article[1]').getByRole('button',{name:'确认并继续',exact:true});
 const old='d=b-a',label='eq:gap',note='改公式6，加入我设立的 $\\delta_0$。检查一下前后文，自动修改不一致的符号。';
 async function setup(permission='完全访问'){
   await page.evaluate(({permission,old,label})=>{
     const c=current();c.entries=[];c.draft='';c.permission=permission;
     state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
     c.turns=Array.from({length:15},(_,i)=>({id:'ann-'+(i+1),question:'第 '+(i+1)+' 轮问题',answer:'第 '+(i+1)+' 轮说明。',segments:[]}));
     const equations=Array.from({length:5},(_,i)=>'$$a_'+i+'='+i+'\\label{eq:k'+i+'}$$');
     equations.push('$$'+old+'\\label{'+label+'}$$');
     c.turns[8].answer='先写出定义。\n\n'+equations.join('\n\n')+'\n\n继续计算。';
     c.turns[9].answer='$$'+old+'\\label{'+label+'}$$';
     c.turns[10].answer='根据公式 \\eqref{9:eq-6} 计算 $d$。';
     renderConversation();persist();
   },{permission,old,label});
   await page.waitForFunction(()=>!restoring);
 }
 async function attach(target,instruction){
   await target.evaluate(el=>el.scrollIntoView({block:'center'}));
   if(await target.evaluate(el=>el.tagName==='P')){
     const point=await target.evaluate(el=>{
       const range=document.createRange();range.selectNodeContents(el);const sel=getSelection();
       sel.removeAllRanges();sel.addRange(range);const r=range.getBoundingClientRect(),p=el.getBoundingClientRect();
       return {x:r.x+r.width/2-p.x,y:r.y+r.height/2-p.y};
     });
     await target.click({position:point,button:'right'});
   }else await target.click({button:'right'});
   await page.locator('#annotate').click();
   await page.locator('#annotation-input').fill(instruction);
   await page.locator('#send-annotation').click();
 }
 const source=page.locator('#ann-9 .equation .math').nth(5);
 const snapshot=()=>page.evaluate(()=>current().turns.map(t=>window.turnRevision.snapshot(t)));
 const histories=()=>page.evaluate(()=>current().turns.slice(0,15).map(t=>t.readingRevisions?.length||0));
 await setup();
 await attach(source,note);
 assert.equal(await page.locator('#composer').inputValue(),'');
 await page.locator('#send').click();
 await decision.waitFor();assert.match(await decision.innerText(),/这道公式/);
 assert.equal(await page.evaluate(()=>current().turns.length),16);
 await decision.locator('textarea').fill('d=b-a+\\delta_0');await confirm.click();
 await page.locator('.thinking-dot').waitFor({state:'detached'});
 await dialog.waitFor({state:'hidden'});const all=await snapshot();
 assert.match(all[8],/d=b-a\+\\delta_0\\label\{eq:gap\}/);
 assert.doesNotMatch(all[9],/delta/);
 assert.match(all[15],/第 9 轮.*\\eqref\{9:eq:gap\}/);
 assert.match(all[15],/第 11 轮.*符号也需核对/);
 assert.doesNotMatch(all[15],/b-a|delta/);
 assert.equal((await histories()).filter(Boolean).length,1);
 const receipt=page.locator('#thread article.turn').last();
 assert.equal(await receipt.locator('.source-updated').innerText(),'原文已更新');
 assert.equal(await receipt.locator('.source-updated').getAttribute('title'),'查看批注时的版本');
 assert.match(await receipt.locator('.citation-comment').innerText(),/加入我设立的/);
 const receiptLink=receipt.locator('.equation-ref');
 // Complete an already pending reveal before the release opens the preview. The
 // queued scroll notification must not dismiss a popup anchored at the new position.
 await receiptLink.evaluate(link=>link.addEventListener('mouseup',()=>{
   const reader=document.getElementById('reader'),before=reader.scrollTop;
   reader.scrollTop+=before>=12?-12:12;
   if(reader.scrollTop===before)throw Error('测试场景必须发生实际滚动');
 },{once:true}));
 await receiptLink.click();
 await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
 assert.match(await page.locator('#equation-preview .math').getAttribute('data-tex'),/delta_0/);
 const readerBounds=await page.locator('#reader').boundingBox();
 await page.mouse.move(readerBounds.x+12,readerBounds.y+readerBounds.height/2);
 await page.mouse.wheel(0,-140);
 await page.locator('#equation-preview').waitFor({state:'detached'});
 await page.reload();
 assert.equal((await receipt.locator('.sent-summary .katex-mathml annotation').textContent()).trim(),old);
 await receipt.getByRole('button',{name:'原文已更新'}).click();
 const history=page.getByRole('dialog',{name:'本轮版本历史'});
 assert.equal(await picker(history).getAttribute('data-version'),'0');
 assert.equal(await history.locator('.citation-history-target .math').getAttribute('data-tex'),old+'\\label{'+label+'}');
 if(process.env.TEXEED_REVISION_ARTIFACTS){
   fs.mkdirSync(process.env.TEXEED_REVISION_ARTIFACTS,{recursive:true});
   await history.screenshot({path:path.join(process.env.TEXEED_REVISION_ARTIFACTS,'annotated-history.png')});
 }
 await history.getByRole('button',{name:'关闭'}).click();
 await receipt.locator('.sent-summary').click();
 await page.waitForFunction(()=>{
   const target=[...document.querySelectorAll('#ann-9 .equation .math')].find(math=>math.dataset.tex.includes('delta_0'));
   const a=target?.getBoundingClientRect(),r=$('reader').getBoundingClientRect();
   return a&&a.height&&a.top>=r.top-.65&&a.bottom<=r.bottom+.65;
 });
 if(process.env.TEXEED_REVISION_ARTIFACTS){
   const dir=process.env.TEXEED_REVISION_ARTIFACTS;fs.mkdirSync(dir,{recursive:true});
   await receipt.scrollIntoViewIfNeeded();await receipt.screenshot({path:path.join(dir,'annotated-revision.png')});
 }
 await setup('执行前询问');await attach(source,'请把「d=b-a」改为「d=b+a」');await page.locator('#send').click();
 const approval=page.getByRole('dialog',{name:'允许修改会话正文？'});
 assert.match(await approval.locator('.revision-approval-question').innerText(),/第 9 轮/);
 assert.deepEqual((await histories()).filter(Boolean),[]);
 await approval.getByRole('button',{name:'拒绝'}).click();
 assert.match(await receipt.locator('.answer').innerText(),/拒绝/);assert.equal(await receipt.locator('.source-updated').count(),0);
 await setup('只读');await attach(source,'请把「d=b-a」改为「d=b+a」');await page.locator('#send').click();
 assert.match(await receipt.locator('.answer').innerText(),/只读/);assert.deepEqual((await histories()).filter(Boolean),[]);
 await setup();await attach(source,'修改公式6，把「d=b-a」改为「d=b-a+x」');await page.locator('#send').click();
 assert.match((await snapshot())[8],/d=b-a\+x/);
 for(const number of ['7','（1:8）','(1:6)','（9：7）','（6：8）']){
   await setup();await attach(source,'改公式'+number+'。');await page.locator('#send').click();
   assert.match(await receipt.locator('.answer').innerText(),/编号不同/);assert.deepEqual((await histories()).filter(Boolean),[]);
 }
 await setup();await attach(source,'改公式（９：６），把「d=b-a」改为「d=b-a+x」');await page.locator('#send').click();
 assert.match((await snapshot())[8],/d=b-a\+x/);
 await setup();await attach(source,'改公式6，拆成两条。');await page.locator('#send').click();
 await decision.locator('textarea').fill('$$d=b$$\n\n$$d=a$$');await confirm.click();
 await decision.filter({hasText:/哪道公式承接/}).waitFor();
 assert.match(await decision.innerText(),/哪道公式承接/);assert.deepEqual((await histories()).filter(Boolean),[]);
 await decision.locator('textarea').fill('$$d=b$$\n\n$$d=a\\label{eq:gap}$$');await confirm.click();
 await page.locator('.thinking-dot').waitFor({state:'detached'});
 await dialog.waitFor({state:'hidden'});
 const split=await snapshot();
 assert.match(split[10],/\\eqref\{9:eq:gap\}/);
 assert.match(split[15],/第 9、11 轮/);
 assert.equal(await page.locator('#ann-11 .equation-ref').innerText(),'(9:7)');
 await page.locator('#ann-11 .equation-ref').click();
 assert.match(await page.locator('#equation-preview .math').getAttribute('data-tex'),/^d=a/);
 await page.keyboard.press('Escape');
 await setup();
 await attach(source,'请把「d=b-a」改为「d=b+a」');
 await attach(page.locator('#ann-9 .equation .math').first(),'把「a_0=0」改为「a_0=1」');
 await attach(page.locator('#ann-10 .equation .math'),'');
 await attach(page.locator('#ann-9 .answer p').filter({hasText:'继续计算。'}),'只解释这句话，不要修改。');
 await page.locator('#composer').fill('请按已填写的批注逐项处理，空白批注仅供参考。');
 await page.locator('#send').click();
 assert.equal((await histories())[8],2);
 assert.equal((await histories())[9],0);
 assert.equal(await receipt.locator('.equation-ref').count(),2);
 assert.equal(await receipt.locator('.source-updated').count(),2);
 assert.match((await snapshot())[8],/继续计算。/);
 assert.equal(await receipt.locator('.sent-summary').count(),4);
 assert.match(await receipt.locator('.citation-comment').last().innerText(),/只解释这句话/);
 assert.equal(await page.evaluate(()=>current().entries.length),0);
 await setup();await attach(source,'请把「d=b-a」改为「d=b+a」');
 await page.evaluate(()=>{current().prototypeAttachments=[{name:'local-upload.txt',selected:true},{name:'local-reference.txt',selected:true}];persist();});
 await page.locator('#send').click();
 assert.equal(await page.evaluate(()=>current().turns.length),15);
 assert.match(await page.locator('#status').innerText(),/请在编辑栏描述要问的问题/);
 await page.locator('#composer').fill('请处理公式批注。');
 await page.locator('#send').click();
 assert.equal(await receipt.locator('.sent-summary').count(),3);
 await page.reload();
 await receipt.locator('.sent-summary').filter({hasText:'local-upload.txt'}).click();
 assert.equal(await receipt.locator('.preview-label').innerText(),'原文 · 2');
 assert.equal(await receipt.locator('.snapshot-scroll').innerText(),'');
 const uploadLink=receipt.locator('.sent-summary').filter({hasText:'local-upload.txt'});
 assert.equal(await uploadLink.evaluate(el=>document.activeElement===el),true);
 await page.keyboard.press('Escape');
 assert.equal(await receipt.locator('.attachment-preview').isHidden(),true);
 assert.equal(await uploadLink.evaluate(el=>document.activeElement===el),true);
 await page.keyboard.press('Enter');
 assert.equal(await receipt.locator('.attachment-preview').isVisible(),true);
 await page.keyboard.press('Tab');
 assert.equal(await receipt.getByRole('button',{name:'关闭原文预览'}).evaluate(el=>document.activeElement===el),true);
 await receipt.getByRole('button',{name:'关闭原文预览'}).click();
 await setup();await attach(source,'解释这一步，别修改。');await page.locator('#send').click();
 await page.locator('#stop').click();assert.deepEqual((await histories()).filter(Boolean),[]);
 await setup();await attach(source,'请修改第10轮的公式。');await page.locator('#send').click();
 assert.match(await receipt.locator('.answer').innerText(),/所选的轮次和指令不同/);assert.deepEqual((await histories()).filter(Boolean),[]);
 await setup();await attach(source,'请把「d=b-a」改为「d=b+a」');
 await attach(page.locator('#ann-10 .equation .math'),'请把「d=b-a」改为「d=b+1」');
 await page.locator('#send').click();
 assert.equal(await page.evaluate(()=>current().turns.length),15);
 assert.match(await page.locator('#status').innerText(),/多个改稿目标/);
 assert.deepEqual((await histories()).filter(Boolean),[]);
 await setup();await attach(source,'请把「d=b-a」改为「d=b+a」');
 await page.locator('#composer').fill('这次先别改，看看批注就好。');await page.locator('#send').click();
 await page.locator('#stop').click();assert.deepEqual((await histories()).filter(Boolean),[]);
 await setup();await attach(source,'请把「d=b-a」改为「d=b+a」');
 await page.locator('#composer').fill('请先审阅，不要修改。');await page.locator('#send').click();
 await page.locator('#stop').click();assert.deepEqual((await histories()).filter(Boolean),[]);
 await setup();await attach(source,'公式6无需修改。');await attach(source,'这段不用改。');
 await attach(source,'这公式改得不错。');await attach(source,'这段加了符号以后更清楚。');
 await page.locator('#send').click();await page.locator('#stop').click();
 assert.deepEqual((await histories()).filter(Boolean),[]);
 await setup();await attach(page.locator('#ann-9-p0 p'),'把「写出定义」改为「给出定义」');
 await page.locator('#send').click();
 assert.match((await snapshot())[8],/先给出定义/);assert.equal(await receipt.locator('.source-updated').count(),1);
 await receipt.locator('.sent-summary').click();
 assert.equal(await page.locator('#ann-9-p0').evaluate(el=>{
   const r=el.getBoundingClientRect(),v=$('reader').getBoundingClientRect();return r.top>=v.top&&r.bottom<=v.bottom;
 }),true);
 console.log('PASS: annotation-bound writeback, same-number isolation, permissions, historic quote, current equation, cross-turn receipt and ambiguous split');
};
