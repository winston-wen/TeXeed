'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

const draftText='合成草稿甲\n第二行合成资料\n第三行保留「请改写第 8 轮：」';
const prefix='请改写第 2 轮：';
const cases={plain:draftText,retarget:'请改写第 4 轮：'+draftText,same:prefix+draftText,empty:''};

async function seed(page,draft){
  await page.evaluate(draft=>{
    const c=current();
    c.draft=draft;
    c.turns=[
      {id:'first',question:'第一轮',answer:'第一轮答复正文。',answeredAt:'2026-12-07T00:00:00Z'},
      {id:'second',question:'第二轮',answer:'第二轮答复正文。',answeredAt:'2026-12-07T00:01:00Z'},
      {id:'third',question:'第三轮',answer:'第三轮已中止。',endedAt:'2026-12-07T00:02:00Z',incomplete:true,endReason:'user'}
    ];
    state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];
    renderConversation();persist();
    const editor=$('composer');editor.focus({preventScroll:true});editor.setSelectionRange(Math.min(3,draft.length),Math.min(3,draft.length));
  },draft);
}
function observation(page){
  return page.evaluate(()=>{
    const editor=$('composer');
    return { draft:editor.value, caret:editor.selectionStart, end:editor.selectionEnd,
      focus:document.activeElement.id, turnCount:current().turns.length, busy:!!running,
      sheet:!!document.querySelector('dialog[open]'), scroll:$('reader').scrollTop };
  });
}
async function popup(page,kind,id='second'){
  const host=kind==='footer'?page.locator('#'+id+' .turn-footer time'):page.locator('#'+id+' .answer p');
  await host.click({button:'right'});
  return page.locator(kind==='footer'?'#reply-footer-menu':'#answer-menu');
}
async function verify(page,kind,key,draft){
  await seed(page,draft);
  const before=await observation(page);
  const menu=await popup(page,kind);
  if(kind==='footer'){
    assert.equal((await observation(page)).focus,'composer');
    assert.equal(await menu.locator('button:focus').count(),0);
    await menu.getByRole('menuitem',{name:'整理这一轮'}).hover();
    assert.equal(await menu.locator('button:focus').textContent(),'整理这一轮');
    await page.keyboard.press('Escape');
    assert.equal(await menu.isHidden(),true);
    assert.equal((await observation(page)).focus,'composer');
    await popup(page,kind);
  }
  await menu.getByRole('menuitem',{name:'请 AI 改这一轮'}).click();
  const after=await observation(page);
  const expected=prefix+(key==='empty'?'':draftText);
  assert.equal(after.draft,expected);
  assert.equal(after.caret,expected.length);
  assert.equal(after.end,after.caret);
  assert.equal(after.focus,'composer');
  assert.equal(after.busy,false);
  assert.equal(after.sheet,false);
  assert.equal(after.turnCount,before.turnCount);
  if(key==='plain'||key==='retarget'){
    await page.keyboard.press(process.platform==='darwin'?'Meta+z':'Control+z');
    const restored=await observation(page);
    assert.equal(restored.draft,draft);
    assert.equal(restored.caret,3,'Undo restores the caret before the command');
  }
  await popup(page,kind);
  await menu.getByRole('menuitem',{name:'请 AI 改这一轮'}).click();
  assert.equal((await observation(page)).draft,expected,'reselecting existing target never stacks the prefix');
  await page.reload();
  assert.equal(await page.locator('#composer').inputValue(),expected);
  await popup(page,'footer','third');
  assert.equal(await page.locator('#reply-footer-menu').isHidden(),true);
  assert.equal(await page.locator('#third .retry-turn').count(),1);
}
(async()=>{
  const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
  const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
  try{
    const baseline=process.env.TEXEED_REVISION_PREFILL_BASELINE;
    if(!baseline){
      const page=await browser.newPage({viewport:{width:876,height:727}});
      const errors=[];page.on('pageerror',e=>errors.push(e.message));await page.goto(url);
      for(const kind of ['footer','body'])for(const [key,draft] of Object.entries(cases))await verify(page,kind,key,draft);
      assert.deepEqual(errors,[]);
      console.log('PASS main draft prefill, preserved caret on Undo, popup focus and no unrequested send');
      return;
    }
    const pages={before:await browser.newPage({viewport:{width:876,height:727}}),
      candidate:await browser.newPage({viewport:{width:876,height:727}})};
    await pages.before.goto(pathToFileURL(path.resolve(baseline)).href+'?test=1');
    await pages.candidate.goto(url);
    const profilers=new Map();
    if(process.env.TEXEED_REVISION_PREFILL_GC==='1')
      for(const page of Object.values(pages))profilers.set(page,await page.context().newCDPSession(page));
    const pairs=[];
    for(let i=0;i<=7;i++){
      const pair={};
      for(const label of i%2?['candidate','before']:['before','candidate']){
        const page=pages[label];
        await seed(page,cases.retarget);
        await popup(page,'footer');
        await profilers.get(page)?.send('HeapProfiler.collectGarbage');
        const used=await page.evaluate(()=>performance.memory.usedJSHeapSize);
        pair[label]=await page.evaluate(async()=>{
          const start=performance.now();
          $('reply-footer-ai').click();
          const dispatchMs=performance.now()-start;
          await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
          return {dispatchMs,settledMs:performance.now()-start,
            sheet:!!document.querySelector('dialog[open]'),visibleControls:[...document.querySelectorAll('button,textarea,[role=button]')]
              .filter(node=>{const r=node.getBoundingClientRect();return r.width>0&&r.height>0&&r.top<innerHeight&&r.bottom>0;}).length};
        });
        await profilers.get(page)?.send('HeapProfiler.collectGarbage');
        pair[label].heapBytes=await page.evaluate(()=>performance.memory.usedJSHeapSize)-used;
        await page.keyboard.press('Escape');
      }
      if(i)pairs.push(pair);
    }
    fs.writeFileSync(process.env.TEXEED_REVISION_PREFILL_REPORT,JSON.stringify({pairs},null,2)+'\n');
  }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
