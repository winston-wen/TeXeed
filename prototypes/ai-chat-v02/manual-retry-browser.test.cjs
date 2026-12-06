'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try { ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright')); }
catch { console.log('SKIP manual retry browser: Playwright unavailable'); process.exit(0); }

(async () => {
  const browser = await chromium.launch({
    headless: true, ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {})
  });
  try {
    const page = await browser.newPage({viewport:{width:876,height:727},deviceScaleFactor:2});
    const errors = [];
    page.on('pageerror',error=>errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');
    await page.clock.install();
    await page.evaluate(async () => {
      await document.fonts.ready;
      const stamps='2026-12-07T05:00:00Z';
      current().turns.push(...Array.from({length:12},(_,i)=>{
        const paragraphs=Array.from({length:5},(_,j)=>'定位用历史正文 '+i+'。第 '+j+' 段。');
        return {id:'retry-history-'+i,question:'已保存的往轮 '+i,answer:paragraphs.join('\n\n'),
          answerHtml:paragraphs.map(p=>'<p>'+p+'</p>').join(''),sentAt:stamps,answeredAt:stamps,incomplete:false,segments:[]};
      }));
      renderTurns();
    });
    const field = page.locator('#composer');
    const read = page.locator('#reader');
    const retry = page.getByRole('button',{name:'重试本轮',exact:true});
    const selectMode = mode => page.evaluate(mode=>document.querySelector('#playback-mode').value=mode,mode);
    const time = () => page.evaluate(()=>JSON.parse(JSON.stringify(current().turns.at(-1))));
    const evidence = [];
    for(const [index,mode] of ['normal','program-failure'].entries()){
      await selectMode(mode);
      const prompt = '原问题 '+index;
      await field.fill(prompt);await page.locator('#send').click();
      if(index===0){
        await page.evaluate(()=>{
          running.turn.answer='保存的旧回答残片。';
          running.turn.answerHtml='<p>保存的旧回答残片。</p>';
          renderTurns();
        });
        await page.locator('#stop').click();
      }else{
        await page.clock.runFor(1800);
      }
      const old = await time();
      const label = ['用户中止','程序中止'][index];
      const footer = page.locator('#'+old.id+'-divider');
      const oldCaption = await footer.locator('.reply-stamp').textContent();
      assert.match(oldCaption,new RegExp(label+'$'));
      if(index===0)assert.equal(old.answer,'保存的旧回答残片。');
      const draft = '和重试无关的草稿 '+index;
      await field.fill(draft);
      await page.evaluate(()=>{cancelReadingRestore();document.querySelector('#reader').scrollTop=0;});
      assert.equal(await read.evaluate(node=>node.scrollTop),0);
      await retry.scrollIntoViewIfNeeded();
      const [button,stamp,row,rule] = await Promise.all([retry.boundingBox(),footer.locator('.reply-stamp').boundingBox(),
        footer.locator('.answer-time').boundingBox(),footer.locator('.answer-divider').boundingBox()]);
      const near=(a,b)=>assert(Math.abs(a-b)<.25,`${a} != ${b}`);
      near(row.height,26.5);near(button.x-stamp.x-stamp.width,12);near(button.height,16.9);near(rule.y-row.y-row.height,16);
      assert(Math.abs(stamp.width-212.68)<1 && Math.abs(button.width-50.793)<1);
      await selectMode('normal');
      if(index===0)await retry.click();else {await retry.focus();await page.keyboard.press('Enter');}
      const pending=await time();
      assert.notEqual(pending.id,old.id);
      assert.equal(pending.prompt,old.prompt);
      assert.equal(await retry.count(),0);
      assert(await read.evaluate(node=>node.scrollTop>700));
      assert.equal(await footer.evaluate(node=>node===document.activeElement),true);
      assert.equal(await field.inputValue(),draft);
      await page.clock.runFor(1800);
      assert.equal(await footer.evaluate(node=>node===document.activeElement),true);
      assert.deepEqual(await page.evaluate(id=>current().turns.find(t=>t.id===id),old.id),old);
      assert.notEqual((await time()).answer,'');
      assert.equal(await field.inputValue(),draft);
      evidence.push({index,button,stamp,row,rule});
    }
    assert.deepEqual(errors,[]);
    console.log(JSON.stringify(evidence));
  } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
