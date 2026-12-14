'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
  try {
    const page = await browser.newPage({ viewport: { width: 898, height: 760 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(async () => {
      await document.fonts.ready;
      current().turns = Array.from({ length: 12 }, (_, index) => ({
        id: 'viewport-' + (index + 1), question: '问题 ' + (index + 1),
        answer: Array.from({length:index===6?44:12},(_,p)=>'第 '+(index+1)+' 轮第 '+(p+1)+' 段，用于辨识视口实际显示的正文。').join('\n\n'),
        collapsed: (index >= 1 && index <= 3) || index===5,
        foldGroup: index >= 1 && index <= 3 ? 'group-2-4' : null,
        sentAt:'2026-12-07T00:00:00Z',answeredAt:'2026-12-07T00:00:00Z'
      }));
      current().draft='未发送的读区草稿';
      current().reading={top:0};
      renderConversation();
    });
    await page.evaluate(() => new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
    await page.evaluate(() => {
      const viewport=$('reader');
      viewport.scrollTop += $('viewport-7').getBoundingClientRect().top - viewport.getBoundingClientRect().top + 448;
    });
    const reading = page.locator('#reader');
    const rect = await reading.boundingBox();
    await page.mouse.move(rect.x + 250, rect.y + 190);
    await page.mouse.wheel(0,48);
    await page.waitForFunction(() => {
      const pos=current().reading;
      return pos?.turnId==='viewport-7'&&pos.turnOffset>490&&pos.turnOffset<500;
    });
    const inset = await page.evaluate(()=>current().reading.turnOffset);
    const relative = id=>page.evaluate(id=>$(id).getBoundingClientRect().top-$('reader').getBoundingClientRect().top,id);
    for (const width of [898, 542]) {
      await page.setViewportSize({width,height:760});
      await page.reload();
      await page.waitForFunction(()=>!restoring&&document.fonts.status==='loaded');
      assert.ok(Math.abs(await relative('viewport-7')+inset)<1,'wrong live turn position at '+width);
      assert.equal(await page.locator('#composer').inputValue(),'未发送的读区草稿');
      assert.equal(await page.locator('#viewport-2 .fold-number').textContent(),'[2 ~ 4]');
    }
    await page.evaluate(() => {
      clearTimeout(scrollTimer);restoring=true;
      current().reading={top:1089.705,turnId:'viewport-3',turnOffset:496};
      conversationStorage.savePosition(current());
    });
    await page.reload();
    await page.waitForFunction(()=>!restoring&&document.fonts.status==='loaded');
    const groupY=await relative('viewport-2');
    const state=await page.evaluate(()=>({reading:current().reading,offset:$('reader').scrollTop,
      representative:readingTurnAnchor('viewport-3')?.id,bounds:$('reader').getBoundingClientRect().toJSON()}));
    assert.ok(Math.abs(groupY)<1,'group representative did not reach the top edge: '+JSON.stringify({groupY,state}));
    assert.equal(await page.locator('#viewport-3').count(),0);
    assert.equal(await page.locator('#viewport-2 .fold-number').textContent(),'[2 ~ 4]');

    for (const width of [898, 542]) {
      await page.setViewportSize({width,height:760});
      const cases=await page.evaluate(()=>{
        const reader=$('reader'), top=reader.getBoundingClientRect().top;
        const rowY=id=>$(id).getBoundingClientRect().top-top+reader.scrollTop;
        return [{offset:rowY('viewport-2')+14,expected:'viewport-2'},
          {offset:rowY('viewport-7')+496,expected:'viewport-7'},
          {offset:reader.scrollHeight+1000,expected:null}];
      });
      for(const {offset,expected} of cases){
        await page.evaluate(offset=>{clearTimeout(scrollTimer);restoring=true;current().reading={top:offset};conversationStorage.savePosition(current());},offset);
        await page.reload();
        await page.waitForFunction(()=>!restoring&&document.fonts.status==='loaded');
        const observed=await page.evaluate(()=>{
          const reader=$('reader'),bounds=reader.getBoundingClientRect();
          const row=[...$('thread').querySelectorAll(':scope > .turn')].find(node=>node.getBoundingClientRect().bottom>bounds.top);
          return {top:reader.scrollTop,max:reader.scrollHeight-reader.clientHeight,turn:row?.id,
            rowY:row?.getBoundingClientRect().top-bounds.top,lastVisible:$('viewport-12').getBoundingClientRect().top<bounds.bottom};
        });
        assert.ok(Math.abs(observed.top-Math.min(offset,observed.max))<1,JSON.stringify(observed));
        if(expected)assert.equal(observed.turn,expected);
        else assert.equal(observed.lastVisible,true);
        if(expected==='viewport-2')assert.ok(Math.abs(observed.rowY+14)<1);
        assert.equal(await page.locator('#viewport-2 .fold-number').textContent(),'[2 ~ 4]');
        assert.equal(await page.locator('#composer').inputValue(),'未发送的读区草稿');
      }
    }

    // New wheel input supersedes even a queued absolute restoration.
    await page.evaluate(()=>{clearTimeout(scrollTimer);restoring=true;current().reading={top:151};conversationStorage.savePosition(current());});
    await page.reload();
    await page.waitForFunction(()=>!restoring&&document.fonts.status==='loaded');
    assert.ok(Math.abs(await reading.evaluate(r=>r.scrollTop)-151)<1);
    const oldY=await reading.evaluate(r=>r.scrollTop);
    await page.evaluate(()=>{
      const version=++readingRestoreVersion;
      setTimeout(()=>restoreReading({top:0},version),120);
    });
    await page.mouse.wheel(0,55);
    await page.waitForTimeout(200);
    assert.ok(await reading.evaluate(r=>r.scrollTop)>oldY+30,'delayed restoration overrode newer scrolling');
    console.log('PASS wheel-saved turn position across cold reopen and width change, compact representative, legacy fallback, stale restore and draft');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
