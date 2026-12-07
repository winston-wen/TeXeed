'use strict';
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const reference = require('../../tests/performance-baselines/macos-ai-reading-columns-20261207/kuma.json');
const answer = readFileSync(path.join(__dirname, '../../tests/TeXeed.Mac.Tests/ai_reading_columns_native/fixture.md'), 'utf8').trimEnd();
const edgeAnswer = readFileSync(path.join(__dirname, '../../tests/TeXeed.Mac.Tests/ai_reading_columns_native/edge-fixture.md'), 'utf8').trimEnd();
const legacyColumns = require('../../tests/TeXeed.Mac.Tests/ai_reading_columns_native/legacy-anchors.json').markdown;
const selectors = ['引头 Before。', '左栏 Alpha 首行。', '左栏 A2。', '右栏 Beta 首行。', '右栏 B2。', '末段 After。'];

(async () => {
  const browser = await chromium.launch({headless:true});
  try {
    const page = await browser.newPage({viewport:{width:1060,height:800}});
    await page.addInitScript(answer=>{
      const key='texeed-ai-baseline-v02-test';
      if(localStorage.getItem(key))return;
      const c={id:'columns-chat',title:'分栏夹具',permission:'只读',draft:'不改变未发送草稿',entries:[],next:1,
        turns:[{id:'columns-turn',question:'比较两列',answer,segments:[],incomplete:false}]};
      localStorage.setItem(key,JSON.stringify({active:c.id,conversations:[c],sampleHistoryVersion:1,visualMediaVersion:1,events:[]}));
    },answer);
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
    const group=page.locator('#columns-turn [data-reading-columns]');
    await group.waitFor();
    assert.equal(await group.locator(':scope > .reading-column').count(),2);
    const report=[];
    for(const expected of reference.layouts){
      const actual=await page.evaluate(async ({width,selectors})=>{
        const shell=document.querySelector('.reading-shell');
        shell.style.width=(width-22)+'px';
        await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
        const turn=document.getElementById('columns-turn'),group=turn.querySelector('[data-reading-columns]');
        const answer=turn.querySelector('.answer');
        const fields=[...answer.querySelectorAll('p')];
        const parts=selectors.map(text=>fields.find(p=>p.textContent===text)?.firstChild);
        const measures=parts.map(node=>{
          const r=document.createRange();r.setStart(node,0);r.setEnd(node,1);
          const bounds=r.getBoundingClientRect();return [bounds.x,bounds.y];
        });
        const selection=getSelection(),kept=!selection.isCollapsed;
        function copy(i,j){
          const r=document.createRange();r.setStart(parts[i],0);r.setEnd(parts[j],parts[j].length);
          selection.removeAllRanges();selection.addRange(r);
          const data=new DataTransfer();
          r.startContainer.parentElement.dispatchEvent(new ClipboardEvent('copy',{clipboardData:data,bubbles:true,cancelable:true}));
          return data.getData('text/plain');
        }
        const columnsClipboard=copy(1,4),clipboard=copy(0,5);
        return {layout:getComputedStyle(group).display,measures,kept,columnsClipboard,clipboard,text:answer.innerText};
      },{width:expected.width,selectors});
      const wide=expected.markdownWidth>=560;
      assert.equal(actual.layout,wide?'grid':'contents',String(expected.width));
      assert.equal(actual.kept,expected.selectionKept,String(expected.width));
      assert.equal(actual.clipboard,expected.clipboard,String(expected.width));
      assert.equal(actual.columnsClipboard,expected.columnsClipboard,String(expected.width));
      assert.ok(!actual.text.includes(':::'),actual.text);
      assert.equal(Math.abs(actual.measures[1][1]-actual.measures[3][1])<.25,wide,actual.measures);
      if(wide)assert.ok(actual.measures[3][0]>actual.measures[1][0]+180,actual.measures);
      report.push({width:expected.width,layout:actual.layout,left:actual.measures[1],right:actual.measures[3],kept:actual.kept});
    }
    assert.equal(await page.evaluate(()=>current().turns[0].answer),answer);
    assert.equal(await page.locator('#composer').inputValue(),'不改变未发送草稿');
    await page.reload();await group.waitFor();
    assert.equal(await page.evaluate(()=>current().turns[0].answer),answer);
    await page.evaluate(source=>{
      const turn=current().turns[0];turn.answer=source;delete turn.answerHtml;delete turn.answerColumnVersion;
      document.querySelector('.reading-shell').style.width='854px';
      renderTurns();persist();
    },edgeAnswer);
    assert.equal(await group.count(),4, 'nested groups should remain recursive');
    assert.equal(await group.first().locator(':scope > .reading-column').count(),2,'empty cell must remain');
    const heading=page.locator('#columns-turn h1').filter({hasText:'列内标题'});
    const innerBody=page.getByText('标题后的正文。',{exact:true});
    assert.equal(await heading.locator('.heading-toggle').count(),0,'wide cell title is not collapsible');
    assert.equal(await page.getByText('公用列间正文。',{exact:true}).isVisible(),false);
    const width=async pixels=>page.evaluate(async px=>{
      document.querySelector('.reading-shell').style.width=px+'px';
      await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    },pixels);
    await width(628);
    assert.equal(await page.getByText('公用列间正文。',{exact:true}).isVisible(),true);
    await heading.locator('.heading-toggle').click();
    assert.equal(await innerBody.isVisible(),false);
    await width(854);
    assert.equal(await heading.locator('.heading-toggle').count(),0);
    assert.equal(await innerBody.isVisible(),true);
    await width(628);
    assert.equal(await heading.locator('.heading-toggle').getAttribute('aria-expanded'),'false');
    assert.equal(await innerBody.isVisible(),false);
    assert.equal(await page.evaluate(()=>current().turns[0].answer),edgeAnswer);
    assert.ok(await page.evaluate(()=>window.turnRevision.snapshot(current().turns[0]).includes(':::::: columns')));
    // The saved bookmark must stay on this source paragraph, not just on
    // the group that owns it. Use the same rich columns as the AppKit fixture.
    await page.evaluate(source=>{
      const turn=current().turns[0];turn.answer=source;turn.sections={};delete turn.answerHtml;delete turn.answerColumnVersion;
      renderTurns();persist();
    },legacyColumns);
    await width(854);
    const saveTarget=()=>page.evaluate(()=>{
      const paragraph=[...document.querySelectorAll('#columns-turn p')].find(p=>p.textContent.startsWith('链接所在段'));
      const block=paragraph.closest('.passage');
      current().bookmarks=[{id:'columns-link',name:'分栏链接',turn:'columns-turn',block:block.id,scope:'block',
        quote:'链接所在段',offset:0,offsetVersion:3}];
      persist();window.refreshUserBookmarkMarkers();
    });
    await saveTarget();
    async function checkTarget(){
      await page.waitForFunction(()=>{
        const text=[...document.querySelectorAll('#columns-turn p')].find(p=>p.textContent.startsWith('链接所在段'));
        const marker=text?.closest('.passage')?.querySelector('.user-bookmark-marker');
        if(!text||!marker)return false;
        const sample=document.createRange();sample.setStart(text.firstChild,0);sample.setEnd(text.firstChild,1);
        return Math.abs(marker.getBoundingClientRect().top-sample.getBoundingClientRect().top-2)<0.5;
      });
    }
    await checkTarget();
    await width(428);await checkTarget();
    await width(854);await checkTarget();
    await page.reload();await checkTarget();
    assert.equal(await page.evaluate(()=>current().bookmarks[0].quote),'链接所在段');
    assert.equal(await page.locator('#composer').inputValue(),'不改变未发送草稿');
    console.log(JSON.stringify(report));
    console.log('PASS columns in source order, 651/650 transition, copy with and without final newline, unchanged source and composer draft');
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
