'use strict';
const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path');

module.exports=async function checkTurnDecision(page){
  await page.evaluate(()=>{
    state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
    const c=current();c.turns=[];c.entries=[];c.draft='';renderConversation();persist();
  });
  await page.keyboard.press('Control+Alt+t');
  await page.locator('#playback-mode').selectOption('decision');
  await page.locator('#close-lab').click();
  await page.locator('#composer').fill('解释你将怎样计算正方形的周长。');await page.locator('#send').click();
  const turn=page.locator('#thread article.turn').first(),form=turn.locator('.decision-question');
  const confirm=turn.locator('.answer-time').getByRole('button',{name:'确认并继续',exact:true});
  const lamp=turn.locator('.answer-time .thinking-dot');
  await lamp.waitFor();
  const headerLamp=page.locator('.app-tab[aria-selected=true] .thinking-dot');
  await headerLamp.waitFor();
  assert.equal(await headerLamp.count(),1);
  assert.equal(await lamp.evaluate(el=>getComputedStyle(el).animationName),'thinking-breathe');
  await form.waitFor();assert(await confirm.isDisabled());
  const choices=await form.locator('.decision-options').evaluate(group=>[group.getBoundingClientRect().height,
    ...Array.from(group.querySelectorAll('label'),label=>label.getBoundingClientRect().top)]);
  assert.ok(Math.abs(choices[0]-22.4)<0.1&&choices[1]===choices[2],JSON.stringify(choices));
  const waitingFooter=turn.locator('.answer-time');
  assert.equal(await waitingFooter.getByRole('status').innerText(),'等待你确认答案');
  assert.equal(await form.getByRole('button',{name:'确认并继续',exact:true}).count(),0);
  const row=await waitingFooter.boundingBox(),primary=await confirm.boundingBox();
  const secondary=await waitingFooter.getByRole('button',{name:'结束本轮',exact:true}).boundingBox();
  const rule=await turn.locator('.turn-footer .answer-divider').boundingBox();
  const near=(a,b)=>assert(Math.abs(a-b)<0.4,`${a} differs from ${b}`);
  near(row.height,28);near(primary.x-row.x,119);near(primary.width,95);
  near(secondary.x-row.x,222);near(secondary.width,80);near(rule.y-row.y,44);
  assert.equal(await confirm.getAttribute('title'),'请先填写或选择答案');
  assert.equal(await lamp.count(),1);
  const id=await turn.getAttribute('id');
  await form.getByLabel('一步步推导').check();await form.getByLabel('先看例子').check();
  assert.equal(await page.evaluate(()=>current().turns[0].decisions),undefined);
  await page.locator('#composer').fill('这是另一个尚未发送的问题');
  await page.reload();
  assert(await form.getByLabel('先看例子').isChecked());assert(await confirm.isEnabled());
  assert.equal(await page.locator('#composer').inputValue(),'这是另一个尚未发送的问题');
  if(process.env.TEXEED_REVISION_ARTIFACTS){
    fs.mkdirSync(process.env.TEXEED_REVISION_ARTIFACTS,{recursive:true});
    await turn.screenshot({path:path.join(process.env.TEXEED_REVISION_ARTIFACTS,'decision-wait.png')});
  }
  const questionId=await form.getAttribute('data-decision');
  await page.locator('#send').click();
  await page.waitForFunction(()=>current().turns[1]?.answeredAt);
  assert.equal(await form.getAttribute('data-decision'),questionId);
  assert(await form.getByLabel('先看例子').isChecked());
  await page.locator('#composer').fill('保留第二份主草稿');
  await page.evaluate(()=>{
    current().turns[1].answer=Array.from({length:32},(_,i)=>'后来问题的第 '+i+' 段。').join('\n\n');
    renderTurns();persist();
  });
  const ids=await page.evaluate(()=>current().turns.map(t=>t.id));
  await confirm.scrollIntoViewIfNeeded();
  const reader=page.locator('#reader'),origin=await reader.evaluate(el=>el.scrollTop);
  await page.evaluate(()=>{
    window.confirmationFocus=[];
    const record=event=>{
      if(event.target.matches('[data-decision-action="confirm"]'))confirmationFocus.push('确认并继续');
      if(event.target.matches('.turn-footer'))confirmationFocus.push('原轮页脚');
      if(event.target.matches('.app')){
        confirmationFocus.push('主窗口');
        document.removeEventListener('focusin',record);
      }
    };
    document.addEventListener('focusin',record);
  });
  await confirm.dblclick();await lamp.waitFor();
  assert.deepEqual(await page.evaluate(()=>confirmationFocus),['确认并继续','原轮页脚','主窗口']);
  assert.equal(await turn.locator('[role=status]').innerText(),'等待 AI 响应');
  assert(await page.locator('.app').evaluate(element=>element===document.activeElement));
  near((await turn.locator('.answer-time').boundingBox()).height,26.5);
  assert.equal(await page.locator('#thread .thinking-dot').count(),1);
  assert.equal(await page.getByRole('button',{name:'确认并继续',exact:true}).count(),0);
  assert(await form.getByLabel('先看例子').isChecked());assert(await form.getByLabel('先看例子').isDisabled());
  assert.equal(await reader.evaluate(el=>el.scrollTop),origin);
  const light=await lamp.evaluate(el=>{
    const rect=el.getBoundingClientRect(),style=getComputedStyle(el);
    return {width:rect.width,height:rect.height,font:parseFloat(style.fontSize),animation:style.animationName};
  });
  assert.deepEqual(light,{width:13,height:13,font:13,animation:'thinking-breathe'});
  await turn.locator('.turn-footer').dblclick();
  assert.equal(await page.locator('#thread .thinking-dot').count(),0);
  await turn.locator('.fold-line').dblclick();await lamp.waitFor();
  if(process.env.TEXEED_REVISION_ARTIFACTS)await page.locator('#reader').screenshot({path:path.join(process.env.TEXEED_REVISION_ARTIFACTS,'decision-resuming.png')});
  await page.emulateMedia({reducedMotion:'reduce'});await page.reload();await lamp.waitFor();
  const blink=await lamp.evaluate(el=>{
    const animation=el.getAnimations()[0];animation.pause();
    return [0,499,500,999,1000].map(time=>{
      animation.currentTime=time;
      const style=getComputedStyle(el);
      return [style.backgroundColor,style.borderTopColor,style.opacity];
    });
  });
  const solid=['rgb(128, 198, 147)','rgb(128, 198, 147)','1'],hollow=['rgba(0, 0, 0, 0)',solid[0],'1'];
  assert.deepEqual(blink,[solid,solid,hollow,hollow,solid]);
  await page.evaluate(()=>renderTurns());assert.equal(await lamp.count(),1);
  await lamp.waitFor({state:'detached'});await page.emulateMedia({reducedMotion:'no-preference'});await page.reload();
  assert.equal(ids[0],id);assert.deepEqual(await page.evaluate(()=>current().turns.map(t=>t.id)),ids);
  assert.match(await turn.locator('.answer').innerText(),/周长就是/);
  assert.equal(await turn.locator('.decision-record').count(),1);
  assert.match(await turn.locator('.decision-record').innerText(),/你的回答　先看例子/);
  assert.equal(await page.locator('#composer').inputValue(),'保留第二份主草稿');
  assert.equal(await lamp.count(),0);

  assert.equal(await page.locator('#thread article.turn').nth(1).locator('.decision-question').count(),0);
  await page.evaluate(()=>{
    const t=current().turns[0];
    turnDecision.wait(t,{id:'continue-then-stop',question:'还要看一个例子吗？',options:['继续'],draft:''});
    turnDecision.showWait(t);
  });
  await form.getByLabel('继续').check();await confirm.click();
  const [owner,other]=await page.evaluate(()=>[current().id,state.conversations.find(c=>c.id!==current().id).id]);
  await page.evaluate(id=>openConversation(id),other);
  await headerLamp.waitFor({state:'detached'});
  assert.equal(await page.locator('#thread .thinking-dot').count(),0);
  await page.evaluate(id=>openConversation(id),owner);await lamp.waitFor();
  await page.locator('#stop').click();await page.reload();
  assert.equal(await lamp.count(),0);
  assert.match(await turn.locator('.answer-time').innerText(),/用户中止/);
  assert.equal(await turn.locator('.decision-record').count(),1);
  assert(await form.getByLabel('继续').isChecked());
  assert(await form.getByLabel('继续').isDisabled());
  const retry=turn.locator('.answer-time').getByRole('button',{name:'重试本轮',exact:true});
  assert.equal(await turn.locator('.answer-time .reply-stamp time').count(),1);
  assert.equal(await retry.count(),1);
  assert.equal(await page.locator('#thread article.turn').nth(1).getByRole('button',{name:'重试本轮',exact:true}).count(),0);
  const footer=turn.locator('.turn-footer'),laterQuestion=page.locator('#thread article.turn').nth(1).locator('.question');
  await footer.focus();
  await page.keyboard.press('Tab');assert(await retry.evaluate(el=>el===document.activeElement));
  await page.keyboard.press('Tab');assert(await laterQuestion.evaluate(el=>el===document.activeElement));
  await page.keyboard.press('Shift+Tab');assert(await retry.evaluate(el=>el===document.activeElement));
  await page.keyboard.press('Shift+Tab');assert(await footer.evaluate(el=>el===document.activeElement));
  await retry.dblclick();await lamp.waitFor();
  assert.equal(await retry.count(),0);
  assert(await page.locator('.app').evaluate(element=>element===document.activeElement));
  await lamp.waitFor({state:'detached'});
  assert.deepEqual(await page.evaluate(()=>current().turns.map(t=>t.id)),ids);
  assert.equal(await turn.locator('.decision-record').count(),2);
  assert.match(await turn.locator('.decision-record').last().innerText(),/你的回答　继续/);
  assert.equal(await page.locator('#composer').inputValue(),'保留第二份主草稿');

  await page.evaluate(()=>{
    const t=current().turns[0];
    turnDecision.wait(t,{id:'continue-after-connection-switch',question:'用哪个角度继续？',options:['沿原方向'],draft:''});
    turnDecision.showWait(t);
  });
  await form.getByLabel('沿原方向').check();
  await confirm.click();
  await lamp.waitFor();
  const alternate=await page.evaluate(()=>{
    const key=KEY+'-workspaces',active=connections.active().id;
    const saved=JSON.parse(localStorage.getItem(key)||'{}');
    const other=saved.connections?.find(connection=>connection.id!==active)?.id||'team';
    localStorage.setItem(key,JSON.stringify({...saved,active:other,activeId:other}));
    return active;
  });
  await page.reload();
  assert.equal(await lamp.count(),0);
  assert.match(await turn.locator('.answer-time').innerText(),/程序中止/);
  assert(await form.getByLabel('沿原方向').isChecked());
  assert(await form.getByLabel('沿原方向').isDisabled());
  await retry.click();
  assert.equal(await lamp.count(),0);
  assert.equal(await retry.count(),1);
  assert.match(await page.locator('body').innerText(),/重新激活本轮原先的连接后继续/);
  await page.evaluate(active=>{
    const key=KEY+'-workspaces',saved=JSON.parse(localStorage.getItem(key));
    localStorage.setItem(key,JSON.stringify({...saved,active,activeId:active}));
  },alternate);
  await page.reload();
  await retry.click();
  await lamp.waitFor();
  await lamp.waitFor({state:'detached'});
  assert.deepEqual(await page.evaluate(()=>current().turns.map(t=>t.id)),ids);
  assert.match(await turn.locator('.decision-record').last().innerText(),/你的回答　沿原方向/);
  assert.equal(await page.locator('#composer').inputValue(),'保留第二份主草稿');

  await page.evaluate(()=>{
    const t=current().turns[0];
    delete current().turns[1].answerHtml;
    const response=Array.from({length:28},(_,i)=>'原轮续答的第 '+(i+1)+' 段。').join('\n\n');
    turnDecision.wait(t,{id:'continue-while-reading',question:'要继续吗？',options:['继续阅读'],results:[response],draft:''});
    renderTurns();
    turnDecision.showWait(t);
  });
  await form.getByLabel('继续阅读').check();
  await confirm.click();await lamp.waitFor();
  const paragraph=page.getByText('后来问题的第 18 段。',{exact:true});
  await paragraph.evaluate(el=>el.scrollIntoView({block:'center'}));
  const initialY=(await paragraph.boundingBox()).y;
  const viewport=await reader.boundingBox();
  await page.mouse.move(viewport.x+viewport.width/2,viewport.y+viewport.height/2);
  await page.mouse.wheel(0,57);
  await page.waitForFunction(y=>Array.from(document.querySelectorAll('#thread p')).some(el=>
    el.textContent==='后来问题的第 18 段。'&&el.getBoundingClientRect().y<y-30),initialY);
  const beforeReply=(await paragraph.boundingBox()).y;
  assert.equal(await page.getByText('原轮续答的第 28 段。',{exact:true}).count(),0);
  await page.getByText('原轮续答的第 28 段。',{exact:true}).waitFor();
  await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
  near((await paragraph.boundingBox()).y,beforeReply);
  assert(await page.locator('.app').evaluate(el=>el===document.activeElement));

  await page.evaluate(()=>{
    const c=current();
    state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
    c.turns=[
      {id:'context-stopped',question:'先前中止的指令',answer:'先前中止的残答',incomplete:true,endReason:'user',
        segments:[{kind:'activity',text:'读取材料',details:'先前中止的操作记录'}]},
      {id:'context-waiting',question:'另一轮用户指令',answer:'另一轮的部分回答',segments:[],
        decision:{id:'earlier-choice',question:'另一轮尚未确认的题面',draft:'不能发出的文字草稿'}},
      {id:'context-target',question:'本轮原任务',answer:'本轮的部分回答',segments:[],
        decision:{id:'target-choice',question:'接下来选什么？',options:['明确选择'],results:['按明确选择完成。'],draft:''}},
      {id:'context-later',question:'后续轮次的用户问题',answer:'后续轮次的答复',segments:[]}
    ];
    renderTurns();persist();
  });
  const target=page.locator('#context-target');
  await target.getByLabel('明确选择').check();
  await target.getByRole('button',{name:'确认并继续',exact:true}).click();
  const request=await page.evaluate(()=>running?.continuation);
  assert.deepEqual(request.history.map(item=>item.id),['context-stopped','context-waiting','context-target']);
  assert.equal(request.history[0].answer,'先前中止的残答');
  assert.equal(request.history[0].incomplete,true);
  assert.equal(request.history[0].observations[0].details,'先前中止的操作记录');
  assert.equal(request.history[1].pendingQuestion,'另一轮尚未确认的题面');
  assert.doesNotMatch(JSON.stringify(request),/不能发出的文字草稿|保留第二份主草稿/);
  assert.equal(request.answer,'明确选择');
  await target.getByText('按明确选择完成。',{exact:true}).waitFor();
  assert.equal(await page.evaluate(()=>current().turns[1].decision.draft),'不能发出的文字草稿');
  assert.equal(await page.evaluate(()=>current().turns[3].answer),'后续轮次的答复');

  await page.evaluate(()=>$('playback-mode').value='normal');
  await page.locator('#composer').fill('另开一轮继续讨论');
  await page.locator('#send').click();
  const waiting=page.locator('#context-waiting');
  const waitingConfirm=waiting.getByRole('button',{name:'确认并继续',exact:true});
  const ordinary=await page.evaluate(()=>({history:running?.history,status:$('status').textContent}));
  assert.deepEqual(ordinary.history?.map(item=>item.id),['context-stopped','context-waiting','context-target','context-later'],ordinary.status);
  assert.equal(ordinary.history[0].observations[0].details,'先前中止的操作记录');
  assert.equal(ordinary.history[1].pendingQuestion,'另一轮尚未确认的题面');
  assert.doesNotMatch(JSON.stringify(ordinary.history),/不能发出的文字草稿/);
  assert(await waitingConfirm.isDisabled());
  assert(await waiting.getByRole('button',{name:'结束本轮',exact:true}).isDisabled());
  const pendingEdit=waiting.getByRole('textbox');
  await pendingEdit.fill('等待新讨论时更新的草稿');
  await pendingEdit.evaluate(input=>input.setSelectionRange(2,5));
  assert(await waitingConfirm.isDisabled());
  await page.waitForFunction(()=>!running);
  assert(await waitingConfirm.isEnabled());
  assert.deepEqual(await pendingEdit.evaluate(input=>[document.activeElement===input,input.selectionStart,input.selectionEnd]),[true,2,5]);
  await page.locator('#composer').fill('另开一轮并停止');
  await page.locator('#send').click();
  await pendingEdit.fill('停止前最后一个字也保存');
  await page.locator('#stop').click();
  await page.reload();
  assert.equal(await pendingEdit.inputValue(),'停止前最后一个字也保存');
  assert(await waitingConfirm.isEnabled());
  console.log('PASS: blocking direction question, explicit confirmation, persistent choices, same-turn continuation and independent draft');
};

// Compare the same composer command through the published 0.6.11 prototype and
// the current one. Both eventually ask for the original text to replace.
if(require.main===module)(async()=>{
  const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
  const {pathToFileURL}=require('node:url');
  const [oldIndex,output]=process.argv.slice(2);
  const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
  if(!oldIndex){
    try{
      const page=await browser.newPage({viewport:{width:1250,height:900}});
      await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
      await module.exports(page);
    }finally{await browser.close();}
    return;
  }
  async function measure(index){
    const page=await browser.newPage({viewport:{width:1250,height:900}});
    const session=await page.context().newCDPSession(page),samples=[];
    const url=pathToFileURL(path.resolve(index)).href+'?test=1';
    try{
      await page.goto(url);
      for(let i=0;i<9;i++){
        await page.evaluate(()=>{
          for(const d of document.querySelectorAll('dialog[open]'))d.close();
          state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
          const c=current();c.permission='完全访问';c.entries=[];c.draft='改写第 1 轮，让计算过程更清楚。';
          c.turns=[{id:'example',question:'周长怎样计算？',answer:'周长等于四边长度之和。',segments:[]}];
          renderConversation();persist();
        });
        await page.waitForFunction(()=>!restoring);
        await session.send('HeapProfiler.collectGarbage');
        await session.send('HeapProfiler.startSampling',{samplingInterval:4096,includeObjectsCollectedByMajorGC:true,includeObjectsCollectedByMinorGC:true});
        const sample=await page.evaluate(async()=>{
          const start=performance.now();$('send').click();
          const writeMs=performance.now()-start;
          await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
          const settledMs=performance.now()-start;
          const question=document.querySelector('.decision-question,dialog.revision-dialog[open]');
          if(!question?.innerText.includes('原句')||current().turns.length!==2)throw Error('未出现预期的改稿澄清题');
          const visibleControls=[...question.querySelectorAll('input,button,textarea,select')].filter(el=>el.getClientRects().length).length;
          return {writeMs,settledMs,visibleControls};
        });
        const {profile}=await session.send('HeapProfiler.stopSampling');
        if(i>=2)samples.push({...sample,sampledBytes:profile.samples.reduce((sum,x)=>sum+x.size,0)});
      }
    }finally{await page.close();}
    return samples;
  }
  try{
    const report={baseline:'a3e798d',chromium:browser.version(),viewport:[1250,900],
      scenario:'Send a revision command for turn 1, wait for the clarification about the original text, 2 warm-ups and 7 samples per build, include 2 animation frames.',
      old:await measure(oldIndex),current:await measure(path.join(__dirname,'index.html'))};
    fs.writeFileSync(output,JSON.stringify(report,null,2)+'\n');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
