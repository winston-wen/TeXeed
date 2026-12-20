'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const page = await browser.newPage({viewport: {width: 900, height: 800}});
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.addInitScript(() => {
      window.reads = [];
      window.writes = [];
      for (const [method, log] of [['getItem', reads], ['setItem', writes]]) {
        const original = Storage.prototype[method];
        Storage.prototype[method] = function(key, ...args) {
          log.push(key); if(method==="getItem" && key.includes("/body/"))window.lastRead=new Error().stack;
          return original.call(this, key, ...args);
        };
      }
    });
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href + '?test=1');
    const bodyKeys = await page.evaluate(() => {
      state.conversations = Array.from({length:5}, (_,k) => ({
        id:'chat-'+k, title:'会话'+k, entries:[], next:1, draft:'草稿'+k,
        turns:Array.from({length:100}, (_,i) => ({
          id:'turn-'+k+'-'+i, question:'第'+i+'问',
          answer:Array.from({length:5}, (_,p) => ('会话'+k+'轮次'+i+'段'+p+'。'+'核对正文位置。'.repeat(40)).slice(0,200)).join('\n\n')
        }))
      }));
      state.reviewPinnedTurns=[{conversationId:'chat-4',turnId:'turn-4-99'}];
      state.active='chat-2'; activeView='chat-2'; openTabs=['chat-0','chat-2']; renderTabs();
      if(!persist()) throw Error('fixture failed to save');
      return JSON.parse(localStorage.getItem(KEY)).conversations.map(c=>c.bodyKey);
    });
    await page.reload(); await page.waitForFunction(()=>!restoring && document.fonts.status==='loaded');
    assert.deepEqual(await page.evaluate(()=>[...new Set(reads.filter(k=>k.includes('/body/')))].sort()),[bodyKeys[0],bodyKeys[2]].sort());
    await page.evaluate(()=>{reads.length=0; writes.length=0;});
    await page.locator('#reader').hover(); await page.mouse.wheel(0,-1450);
    await page.waitForFunction(()=>writes.length>0);
    const measure=()=>page.evaluate(()=>{
      const top=document.getElementById('reader').getBoundingClientRect().top;
      const paragraph=[...document.querySelectorAll('#thread .passage')].find(el=>el.getBoundingClientRect().bottom>top);
      return {...readingPosition(),anchor:paragraph.id,offset:paragraph.getBoundingClientRect().top-top};
    });
    const before=await measure();
    const saved=await page.evaluate(()=>({keys:[...writes],position:JSON.parse(localStorage.getItem(KEY+'/position/'+state.active))}));
    assert(saved.keys.length>0 && saved.keys.every(k=>k.endsWith('/position/chat-2')),JSON.stringify(saved.keys));
    assert.deepEqual(await page.evaluate(()=>reads.filter(k=>k.includes('/body/'))),[]);
    assert.equal(saved.position.turnId,before.turnId);
    assert.equal(saved.position.turnOffset,before.turnOffset);
    assert(before.anchor);
    await page.reload(); await page.waitForFunction(()=>!restoring && document.fonts.status==='loaded');
    const after=await measure();
    assert.equal(after.anchor,before.anchor);
    assert(Math.abs(after.offset-before.offset)<2);
    assert.equal(await page.locator('#composer').inputValue(),'草稿2');
    await page.evaluate(()=>{writes.length=0;reads.length=0;});
    await page.locator('#turn-2-99-divider').dblclick();
    const folded=await page.evaluate(()=>({
      keys:JSON.parse(localStorage.getItem(KEY)).conversations.map(c=>c.bodyKey),
      bodies:writes.filter(key=>key.includes('/body/')),
      reads:reads.filter(key=>key.includes('/body/'))
    }));
    assert.deepEqual(folded.reads,[]);
    assert.deepEqual(folded.bodies,[folded.keys[2]]);
    assert.deepEqual(folded.keys.map((key,i)=>key!==bodyKeys[i]),[false,false,true,false,false]);
    await page.reload(); await page.waitForFunction(()=>!restoring);
    assert.equal(await page.locator('#turn-2-99-divider .fold-number').innerText(),'[100]');
    // A tab remains the owner of its unsent text when its container changes size.
    await page.locator('#composer').fill('四格未发草稿');
    await page.setViewportSize({width:586,height:368});
    await page.locator('[data-tab="chat-0"] .tab-label').click();
    assert.equal(await page.locator('#composer').inputValue(),'草稿0');
    await page.locator('[data-tab="chat-2"] .tab-label').click();
    assert.equal(await page.locator('#composer').inputValue(),'四格未发草稿');
    await page.locator('#composer').fill('草稿2');
    await page.setViewportSize({width:900,height:800});
    await page.evaluate(()=>{for(const id of [...openTabs])closeTab(id);});
    await page.reload(); await page.waitForFunction(()=>!document.getElementById('closed').hidden);
    assert.deepEqual(await page.evaluate(()=>reads.filter(k=>k.includes('/body/'))),[],await page.evaluate(()=>window.lastRead));
    const historyTab = page.locator('#workspace-tabs [data-tab="history"]');
    await page.locator('#ai-menu-button').click();
    assert.equal(await page.locator('#ai-menu [data-recent]').count(),0);
    assert.equal(await page.locator('#ai-recent').isDisabled(),true);
    await page.locator('#ai-menu [data-manage]').click();
    const historyRow = page.getByRole('button', {name:'打开对话：会话2', exact:true});
    // Viewing the catalog and renaming a closed conversation need no transcript.
    const other = page.getByRole('button', {name:'打开对话：会话3', exact:true});
    await other.press('F2');
    await page.getByLabel('修改历史标题').fill('改名会话3');
    await page.getByLabel('修改历史标题').press('Enter');
    assert.deepEqual(await page.evaluate(()=>reads.filter(k=>k.includes('/body/'))),[]);
    const selectedKey=await page.evaluate(()=>JSON.parse(localStorage.getItem(KEY)).conversations.find(c=>c.id==='chat-2').bodyKey);
    await historyRow.click();
    await page.waitForFunction(() => activeView === 'chat-2');
    assert.equal(await page.locator('#composer').inputValue(), '草稿2');
    await historyTab.locator('.tab-label').click();
    await historyRow.press('Enter');
    await page.waitForFunction(() => activeView === 'chat-2');
    assert.deepEqual(await page.evaluate(() => openTabs), ['history', 'chat-2']);
    assert.deepEqual(await page.evaluate(()=>[...new Set(reads.filter(k=>k.includes('/body/')))]),[selectedKey]);
    assert.equal(await page.evaluate(()=>state.conversations.find(c=>c.id==='chat-3').title),'改名会话3');
    await page.evaluate(()=>localStorage.setItem(KEY+'/position/chat-2','{'));
    await page.reload();
    await page.waitForFunction(()=>!restoring && activeView==='chat-2');
    assert.equal(await page.locator('#composer').inputValue(), '草稿2');
    assert.deepEqual(errors,[]);
    console.log('PASS five expanded 100 × 1000 conversations: 2 open bodies, position-only writes, same paragraph and offset, 0 bodies with no tabs.');
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
