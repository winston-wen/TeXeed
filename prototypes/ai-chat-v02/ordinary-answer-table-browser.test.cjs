'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const kuma = require('../../tests/performance-baselines/macos-ai-ordinary-table-0629-20261209/kuma.json');
const cellStyle = require('../../tests/performance-baselines/macos-ai-ordinary-table-20261207/kuma.json');
const fixtures = path.join(__dirname, '../../tests/TeXeed.Mac.Tests/ai_ordinary_table_native');
const fixture = fs.readFileSync(path.join(fixtures, 'fixture.md'), 'utf8').trimEnd();
const emptyFixture = fs.readFileSync(path.join(fixtures, 'empty-cell.md'), 'utf8').trimEnd();

async function seed(page, theme, answer = fixture) {
  await page.evaluate(async ({answer, theme}) => {
    await document.fonts.ready;
    document.documentElement.dataset.theme = theme;
    const conversation = current();
    conversation.draft = '保留未发送草稿';
    conversation.turns = [{id:'ordinary-reference', question:'普通表格对照', answer,
      sentAt:'2026-12-07T00:00:00Z', answeredAt:'2026-12-07T00:00:10Z', incomplete:false}];
    renderConversation();
  }, {answer, theme});
}

async function verifyEmptyCell(page, theme) {
  await seed(page, theme, emptyFixture);
  for (const width of [876, 450]) {
    await page.setViewportSize({width, height:727});
    const cell=page.locator('#ordinary-reference .answer .ordinary-answer-table tbody td').last();
    assert.equal((await cell.textContent()).trim(),'');
    const bounds=await cell.boundingBox();
    await cell.click({position:{x:bounds.width-4.5,y:bounds.height/2}});
    const rail=await page.evaluate(()=>{
      const track=document.querySelector('.reading-vertical-rail');
      return {width:track.getBoundingClientRect().width, thumb:track.firstElementChild.getBoundingClientRect().height>0,
        focus:document.activeElement.className, selection:getSelection().toString()};
    });
    assert.equal(rail.width,kuma.panes[width].verticalRail.width);
    assert.equal(rail.thumb,kuma.readingRailThumb.withoutOverflow);
    assert.match(rail.focus,/\btable-wrap\b/);
    assert.equal(rail.selection,kuma.cellClickSelection);
    await page.keyboard.press('Tab');
    assert.match(await page.evaluate(()=>document.activeElement.className),/\bturn-footer\b/);
  }
}

async function gather(page, source, width, tab = false) {
  const index = Number(source === 'B'), refs = kuma.frames[source+'/'+width];
  const table = page.locator('#ordinary-reference .answer .table-wrap > table').nth(index);
  const wrapper=table.locator('xpath=parent::*');
  await table.scrollIntoViewIfNeeded();
  await wrapper.evaluate(el=>{el.scrollLeft=0;});
  const snapshot = await table.evaluate((grid, source) => {
    const wrap=grid.closest('.table-wrap'), answer=grid.closest('.answer');
    const body=grid.getBoundingClientRect(), viewport=wrap.getBoundingClientRect();
    const rows=[...grid.rows], header=rows[0].cells[0], ink=getComputedStyle(header);
    const reader=document.querySelector('#reader'), clip=reader.getBoundingClientRect();
    const paneX=document.querySelector('#chat').getBoundingClientRect().left;
    function baseline(which) {
      const p=[...answer.querySelectorAll('.passage-body > p')].find(el=>el.textContent.includes(
        which==='before'?'表前正文 '+source+'0':'表后正文 '+source+'1'));
      const mark=document.createElement('span');mark.style='display:inline-block;width:0;height:0;vertical-align:baseline';
      p.append(mark);const value=mark.getBoundingClientRect().top;mark.remove();return value;
    }
    const before=body.top-baseline('before')-4.95, after=baseline('after')-18.45-viewport.bottom;
    return {viewport:wrap.clientWidth, tableLeft:viewport.left-paneX,
      readingClip:{left:clip.left-paneX,width:reader.clientWidth},
      verticalRail:{left:clip.left-paneX+reader.clientWidth,width:reader.offsetWidth-reader.clientWidth},
      columns:[...rows[0].cells].map(c=>c.getBoundingClientRect().width),
      rows:rows.map(r=>r.getBoundingClientRect().height), textAlign:rows.flatMap(row=>[...row.cells].map(c=>getComputedStyle(c).textAlign)),
      header:ink.backgroundColor,line:ink.borderBottomColor,fontWeight:ink.fontWeight,
      before,after,scrollEnd:wrap.scrollWidth-wrap.clientWidth};
  },source);
  if (tab) {
    const cell=table.locator('tbody td').first();
    const bounds=await cell.boundingBox();
    await cell.click({position:{x:bounds.width-5,y:bounds.height/2}});
    snapshot.clickFocus=await page.evaluate(()=>document.activeElement.className);
    snapshot.clickSelection=await page.evaluate(()=>getSelection().toString());
    await page.keyboard.press('Tab');
    snapshot.tabFocus=await page.evaluate(()=>document.activeElement.className);
  }
  const last=table.locator('tbody tr').last().locator('td').last();
  const visibility=()=>last.evaluate(td=>{
    const range=document.createRange();
    range.selectNodeContents(td);
    const cell=td.getBoundingClientRect(), text=range.getBoundingClientRect();
    const clip=td.closest('.table-wrap').getBoundingClientRect();
    const full=box=>box.left>=clip.left-.5&&box.right<=clip.right+.5;
    return {cell:full(cell), text:full(text), partial:!full(text)&&text.left<clip.right&&text.right>clip.left};
  });
  snapshot.startVisibility=await visibility();
  if (snapshot.scrollEnd) {
    await wrapper.scrollIntoViewIfNeeded();
    const bounds=await wrapper.boundingBox();
    await page.mouse.move(bounds.x + Math.min(bounds.width / 2, 100), bounds.y + 16);
    await page.mouse.wheel(2400,0);
    await wrapper.evaluate(el=>new Promise(done=>{
      const until=performance.now()+500;
      const check=()=>{
        if(el.scrollLeft>=el.scrollWidth-el.clientWidth-1||performance.now()>=until)done();
        else requestAnimationFrame(check);
      };
      requestAnimationFrame(check);
    }));
  }
  snapshot.scrolled=await wrapper.evaluate(el=>el.scrollLeft);
  snapshot.endVisibility=await visibility();
  if (!process.env.TEXEED_TABLE_RAW) {
    const close=(a,b,d=.08)=>assert(Math.abs(a-b)<d,`${source}/${width}: ${a} != ${b}`);
    close(snapshot.viewport,refs.viewport,1.01);
    close(snapshot.tableLeft,kuma.tableLeft);
    for (const [part, rect] of Object.entries(kuma.panes[width])) {
      for (const [edge, expected] of Object.entries(rect)) close(snapshot[part][edge],expected);
    }
    assert.equal(snapshot.columns.length,refs.columns.length);
    assert.equal(snapshot.rows.length,refs.rows.length);
    snapshot.columns.forEach((w,i)=>close(w,refs.columns[i]));
    snapshot.rows.forEach((h,i)=>close(h,refs.rows[i]));
    snapshot.textAlign.forEach(value=>assert.equal(value,'left'));
    const theme = await page.evaluate(() => document.documentElement.dataset.theme);
    const rgb=h=>'rgb('+[1,3,5].map(i=>parseInt(h.slice(i,i+2),16)).join(', ')+')';
    assert.equal(snapshot.header,rgb(cellStyle.colors[theme].header));
    assert.equal(snapshot.line,rgb(cellStyle.colors[theme].line));
    assert.equal(snapshot.fontWeight,'400');
    close(snapshot.before,refs.precedingGap,.25);
    close(snapshot.after,refs.followingGap,.25);
    close(snapshot.scrollEnd,refs.scrollEnd,.51);
    close(snapshot.scrolled,refs.nativeEnd,1.01);
    const visibility=[snapshot.startVisibility,snapshot.endVisibility];
    assert.deepEqual(visibility.map(value=>value.cell),refs.lastCellComplete);
    assert.deepEqual(visibility.map(value=>value.text),refs.lastCellTextComplete);
    assert.deepEqual(visibility.map(value=>value.partial),refs.lastCellTextPartlyVisible);
    if (tab) {
      assert.match(snapshot.clickFocus,/\btable-wrap\b/);
      assert.equal(snapshot.clickSelection,kuma.cellClickSelection);
      assert.match(snapshot.tabFocus,/\bturn-footer\b/);
    }
  }
  return snapshot;
}

async function measure(page) {
  const heapProbe=process.env.TEXEED_TABLE_RETAINED_HEAP
    ?await page.context().newCDPSession(page):null;
  const retained=async()=>{
    await heapProbe.send('HeapProfiler.collectGarbage');
    return (await heapProbe.send('Runtime.getHeapUsage')).usedSize;
  };
  await page.setViewportSize({width:876,height:727});
  const liveBefore=heapProbe?await retained():null;
  const initial=await page.evaluate(()=>({heap:performance.memory?.usedJSHeapSize,start:performance.now()}));
  await seed(page,'dark');
  const sync=await page.evaluate(start=>{
    document.querySelector('#ordinary-reference table').getBoundingClientRect();
    return performance.now()-start;
  },initial.start);
  const ready=await page.evaluate(async start=>{
    await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    return performance.now()-start;
  },initial.start);
  const resizeStart=await page.evaluate(()=>performance.now());
  await page.setViewportSize({width:450,height:727});
  const result=await page.evaluate(async ({initial,sync,ready,resizeStart})=>{
    $('reader').getBoundingClientRect();
    const resizeSyncMs=performance.now()-resizeStart;
    await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    const area=$('reader').getBoundingClientRect();
    const controls=[...$('thread').querySelectorAll('button,[role="button"],[role="scrollbar"]')].filter(el=>{
      const r=el.getBoundingClientRect();return r.top<area.bottom&&r.bottom>area.top&&r.width>0;
    }).length;
    return {renderSyncMs:sync,renderSettledMs:ready,resizeSyncMs,resizeSettledMs:performance.now()-resizeStart,
      visibleControls:controls,netHeapBytes:initial.heap==null?null:performance.memory.usedJSHeapSize-initial.heap};
  },{initial,sync,ready,resizeStart});
  if(heapProbe){
    result.retainedHeapBytes=await retained()-liveBefore;
    await heapProbe.detach();
  }
  return result;
}

(async () => {
  const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,args:['--enable-precise-memory-info']});
  try {
    const url=pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
    const baseline=process.env.TEXEED_ORDINARY_TABLE_BASELINE;
    if(baseline){
      const before=await browser.newPage({viewport:{width:876,height:727}}),candidate=await browser.newPage({viewport:{width:876,height:727}});
      await before.goto(pathToFileURL(path.resolve(baseline)).href+'?test=1');
      await candidate.goto(url);
      const pages={before,candidate},pairs=[];
      for(let i=0;i<=7;i++){
        const pair={};
        for(const k of i%2?['candidate','before']:['before','candidate'])pair[k]=await measure(pages[k]);
        if(i)pairs.push(pair);
      }
      if(process.env.TEXEED_ORDINARY_TABLE_REPORT)fs.writeFileSync(process.env.TEXEED_ORDINARY_TABLE_REPORT,JSON.stringify({pairs},null,2)+'\n');
      return;
    }
    const snapshots={};
    for(const theme of ['dark','light']) {
      const page=await browser.newPage({viewport:{width:876,height:727}});
      const errors=[];page.on('pageerror',e=>errors.push(e.message));
      await page.goto(url);
      await seed(page,theme);
      for(const width of [876,450]) {
        await page.setViewportSize({width,height:727});
        for(const kind of ['A','B']) snapshots[`${theme}/${kind}/${width}`]=await gather(page,kind,width,kind==='A');
      }
      if (!process.env.TEXEED_TABLE_RAW) await verifyEmptyCell(page, theme);
      assert.deepEqual(errors,[]);
      await page.close();
    }
    console.log(JSON.stringify(snapshots));
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
