'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try { ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright')); }
catch { console.log('SKIP composer queue browser: Playwright unavailable'); process.exit(0); }

(async () => {
  const browser = await chromium.launch({
    headless: true, ignoreDefaultArgs: ['--hide-scrollbars'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {})
  });
  try {
    const page = await browser.newPage({ viewport: { width: 876, height: 727 }, deviceScaleFactor: 2 });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
    await page.clock.install();
    await page.evaluate(async () => {
      await document.fonts.ready;
      const paragraphs=Array.from({length:72},(_,i)=>'队列定位夹具：第 '+i+' 段。');
      const stamp='2026-12-07T05:00:00Z';
      current().turns.push({id:'queue-long-history',question:'保留这份长会话',answer:paragraphs.join('\n\n'),
        answerHtml:paragraphs.map(text=>'<p>'+text+'</p>').join(''),sentAt:stamp,answeredAt:stamp,incomplete:false,segments:[]});
      renderTurns();
    });
    const field = page.locator('#composer'), rows = page.locator('.composer-queue-row');
    const label = page.locator('.composer-queue-row .composer-queue-label');
    const part = name => page.locator(name).boundingBox();
    const near = (a,b,tolerance=.09) => assert(Math.abs(a-b)<tolerance, `${a} != ${b}`);
    const expectDock = async (count, paused) => {
      const dock = await part('#composer-follow-ups'), header = await part('.composer-queue-header');
      const list = await part('.composer-queue-list'), editor = await part('.composer-shell > .code-editor');
      near(dock.x,21);near(dock.width,840);near(header.y-dock.y,5);
      near(header.height,paused?21.29:15.96);near(list.y-header.y-header.height,0);
      near(list.height,count*22.29);near(dock.y+dock.height,editor.y);
      near(dock.height,header.height+list.height+11);
      for(let index=0;index<count;index++){
        const row = await rows.nth(index).boundingBox();
        near(row.y-list.y,3+22.29*index);near(row.height,19.29);
      }
      if(paused){
        const resume=await part('#resume-composer-queue');
        near(resume.x,794);near(resume.width,64);near(resume.height,21.29);
      }
      return { dock, header, list, editor };
    };
    const enqueue = async text => { await field.fill(text); await page.locator('#composer-enqueue').click(); };
    const question = '先发送这条夹具消息';
    await field.fill(question);await page.locator('#send').click();
    const before = await part('.composer-shell > .code-editor');
    await enqueue('第一条队列消息');
    const one = await expectDock(1,false);
    near(one.editor.y,before.y);
    await enqueue('第二条队列消息');
    const two = await expectDock(2,false);
    near(two.editor.y,one.editor.y);

    for(const [theme,ink,muted] of [['light','rgb(31, 35, 40)','rgb(101, 109, 118)'],['dark','rgb(255, 241, 243)','rgb(195, 183, 184)']]){
      const colors=await page.evaluate(theme=>{
        document.documentElement.dataset.theme=theme;
        return ['.composer-queue-row .composer-queue-label','.composer-queue-row button','#composer-queue-heading'].map(s=>getComputedStyle(document.querySelector(s)).color);
      },theme);
      assert.deepEqual(colors,[ink,ink,muted]);
    }
    assert.match(await label.first().evaluate(n=>getComputedStyle(n).fontFamily),/TeXeed Noto Emoji.*TeXeed Twemoji/);
    const first = rows.first(), second = rows.nth(1);
    const actions = first.locator('button');
    assert.deepEqual(await actions.evaluateAll(nodes=>nodes.map(n=>getComputedStyle(n).lineHeight)),Array(5).fill('17.29px'));
    assert.deepEqual(await actions.allTextContents(), ['×','转为引导','↓','↑','编辑']);
    const boxes = await Promise.all((await actions.all()).map(item=>item.boundingBox()));
    [20.893,64,18.137,18.137,38].forEach((width,index)=>{
      near(boxes[index].width,width);
      if(index)near(boxes[index-1].x-boxes[index].x-boxes[index].width,2);
    });
    await actions.first().focus();
    await page.keyboard.press('Tab');
    assert.equal(await page.evaluate(() => document.activeElement.dataset.action), 'convert');
    await page.keyboard.press('Tab');
    assert.equal(await page.evaluate(() => document.activeElement.dataset.action), 'down');
    await first.getByRole('button',{name:'上移'}).click();
    assert.equal(await page.evaluate(() => document.activeElement.dataset.action), 'up');
    assert.deepEqual(await label.allTextContents(), ['排队 · 等待  第一条队列消息','排队 · 等待  第二条队列消息']);
    await second.getByRole('button',{name:'上移'}).click();
    assert.deepEqual(await label.allTextContents(), ['排队 · 等待  第二条队列消息','排队 · 等待  第一条队列消息']);
    assert.equal(await page.evaluate(() => document.activeElement.tagName), 'MAIN');
    await first.getByRole('button',{name:'下移'}).click();
    await second.getByRole('button',{name:'编辑消息文字'}).click();
    const inline = page.getByRole('textbox',{name:'编辑排队消息'});
    near((await inline.boundingBox()).height,45);
    assert(await inline.evaluate(node => node === document.activeElement));
    assert.equal(await inline.evaluate(n=>getComputedStyle(n).borderColor),'rgb(86, 157, 229)');
    await inline.evaluate(n=>n.blur());
    await inline.hover();
    assert.equal(await inline.evaluate(n=>getComputedStyle(n).borderColor),'rgb(126, 180, 234)');
    await inline.focus();
    await inline.fill('abc');
    await inline.evaluate(n=>n.setSelectionRange(1,1));
    await inline.press('Control+Enter');
    await inline.press('Escape');
    assert.deepEqual(await inline.evaluate(n=>[n.value,n.selectionStart,n===document.activeElement]),['abc',1,true]);
    await inline.press('Enter');
    assert.equal(await inline.inputValue(),'a\nbc');
    await inline.press('Control+a');
    assert.deepEqual(await inline.evaluate(n=>[n.selectionStart,n.selectionEnd]),[0,4]);
    await inline.press('Tab');
    assert.equal(await page.evaluate(()=>document.activeElement.textContent),'保存');
    await page.keyboard.press('Shift+Tab');
    assert(await inline.evaluate(n=>document.activeElement===n));
    for(const [value,height] of [['a\nb',46.5],['a\nb\n',62.75],['1\n2\n3\n4\n5',95.25],['abc',45]]){
      await inline.fill(value);
      near((await inline.boundingBox()).height,height);
    }
    await inline.fill('第二条已编辑');
    await page.getByRole('button',{name:'保存消息文字'}).click();
    assert.deepEqual(await label.allTextContents(), ['排队 · 等待  第一条队列消息','排队 · 等待  第二条已编辑']);
    await enqueue('应该删除的消息');
    await rows.last().getByRole('button',{name:'删除这条待处理消息'}).click();
    assert.equal(await rows.count(),2);
    await enqueue('只引导当前轮');
    await rows.last().getByRole('button',{name:'将排队消息交给当前任务'}).click();
    const steering=rows.last();
    assert.match(await steering.textContent(), /引导 · 发送中  只引导当前轮/);
    assert.deepEqual(await steering.locator('button').allTextContents(),['×']);
    assert(await steering.getByRole('button',{name:'删除这条待处理消息'}).isDisabled());
    await field.fill('不提交的独立草稿');
    await page.evaluate(() => {const reader=document.querySelector('#reader');cancelReadingRestore();reader.scrollTop=0;});
    assert(await page.locator('#reader').evaluate(node=>node.scrollHeight-node.clientHeight>600));
    await page.clock.runFor(1800);
    assert.equal(await page.evaluate(() => current().turns.at(-1).prompt),'第一条队列消息');
    assert(await page.locator('#reader').evaluate(node=>node.scrollTop>600));
    assert.equal(await field.inputValue(),'不提交的独立草稿');
    await page.locator('#stop').click();
    const paused = await expectDock(1,true);
    assert.equal(await page.locator('#composer-queue-heading').textContent(),'待处理消息 · 已暂停');
    assert.equal(await rows.first().getByRole('button',{name:'将排队消息交给当前任务'}).count(),0);
    await page.evaluate(() => {const reader=document.querySelector('#reader');cancelReadingRestore();reader.scrollTop=0;});
    await page.locator('#resume-composer-queue').click();
    assert.equal(await page.evaluate(() => current().turns.at(-1).prompt),'第二条已编辑');
    assert(await page.locator('#reader').evaluate(node=>node.scrollTop>600));
    assert(await page.locator('#composer-follow-ups').isHidden());
    assert.equal(await field.inputValue(),'不提交的独立草稿');
    await page.evaluate(() => {
      current().entries = ['first','second'].map((id,i)=>({id,number:i+1,title:id,question:'',selected:!i,
        sources:[{file:'main.tex',startLine:1,endLine:1,text:'source '+id}]}));
      renderEntries();
    });
    await enqueue('');
    assert.deepEqual(await page.evaluate(()=>current().entries.map(e=>e.id)),['second']);
    await field.fill('保留下一条草稿');
    await page.clock.runFor(1800);
    assert.deepEqual(await page.evaluate(()=>{
      const c=current(), turn=c.turns.at(-1);
      return [turn.prompt,turn.request.annotations.map(e=>[e.id,e.question,e.sources[0].text]),
              c.entries.map(e=>e.id),c.prototypeFollowUps.length];
    }),['',[['first','','source first']],['second'],0]);
    assert.equal(await field.inputValue(),'保留下一条草稿');
    assert.deepEqual(await page.evaluate(()=>{
      current().prototypeQueuePaused=true;
      current().prototypeFollowUps=Array.from({length:11},(_,i)=>({id:'q'+i,prompt:'消息',kind:'queue',state:'pending'}));
      renderComposerFollowUps();
      const list=document.querySelector('.composer-queue-list');
      return [2,1,-1].map(deltaY=>{
        list.dispatchEvent(new WheelEvent('wheel',{deltaY,deltaMode:1,cancelable:true}));
        return list.scrollTop;
      });
    }),[48,48,0]);
    await rows.nth(0).locator('[data-action=edit]').click();
    await rows.nth(0).locator('textarea').fill('保留第一条草稿');
    await rows.nth(1).locator('[data-action=edit]').click();
    await rows.nth(1).locator('textarea').fill('只保存第二条');
    await rows.nth(1).getByRole('button',{name:'保存消息文字'}).click();
    assert.equal(await rows.nth(0).locator('textarea').inputValue(),'保留第一条草稿');
    assert.deepEqual(await page.evaluate(()=>current().prototypeFollowUps.slice(0,2).map(m=>m.prompt)),['消息','只保存第二条']);
    await page.evaluate(()=>{
      current().prototypeFollowUps=[{id:'failed',prompt:'失败消息',state:'failed',kind:'queue'}];
      renderComposerFollowUps();
    });
    const retry=rows.locator('[data-action=retry]');
    await retry.press('Space');
    assert.equal(await page.evaluate(()=>current().prototypeFollowUps[0].state),'failed');
    await retry.press('Enter');
    assert.equal(await page.evaluate(()=>current().prototypeFollowUps[0].state),'pending');
    for(const prompt of ['第一\r\n第二\r\n第三','第一\n\n第三','第一\n第二\n']){
      await page.evaluate(prompt=>{
        current().prototypeFollowUps=[{id:'lines',prompt,state:'pending',kind:'queue'}];
        renderComposerFollowUps();
      },prompt);
      near((await rows.boundingBox()).height,51.87);
      near((await rows.locator('button').first().boundingBox()).height,51.87);
      assert.equal(await label.getAttribute('title'),prompt);
    }
    const editRow=()=>rows.locator('[data-action=edit]').click();
    const saveRow=()=>rows.getByRole('button',{name:'保存消息文字'}).click();
    await editRow();
    assert.deepEqual(await inline.evaluate(n=>[n.selectionStart,n.selectionEnd]),[0,0]);
    await inline.fill(' \t ');
    await saveRow();
    assert(await inline.isVisible());
    await inline.fill('  abc  \n尾行  ');
    await saveRow();
    assert.equal(await label.getAttribute('title'),'  abc  \n尾行  ');
    await page.evaluate(()=>{
      Object.assign(current().prototypeFollowUps[0],{annotations:[{id:'a'}],prototypeAttachments:[{},{}]});
      renderComposerFollowUps();
    });
    await editRow();
    await inline.fill('');
    await saveRow();
    assert.equal(await label.textContent(),'排队 · 等待  引用与附件  [引用/附件 2]');
    assert.equal(await label.getAttribute('title'),'');
    assert.deepEqual(errors,[]);
    console.log(JSON.stringify({one,two,paused}));
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode=1; });
