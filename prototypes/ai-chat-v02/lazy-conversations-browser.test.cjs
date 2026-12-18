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
    await page.evaluate(()=>{writes.length=0;});
    await page.locator('#reader').hover(); await page.mouse.wheel(0,-1450);
    await page.waitForTimeout(600);
    const before=await page.evaluate(()=>readingPosition());
    const saved=await page.evaluate(()=>({keys:[...writes],position:JSON.parse(localStorage.getItem(KEY+'/position/'+state.active))}));
    assert(saved.keys.length>0 && saved.keys.every(k=>k.endsWith('/position/chat-2')),JSON.stringify(saved.keys));
    assert.equal(saved.position.anchor,before.anchor);
    await page.reload(); await page.waitForFunction(()=>!restoring && document.fonts.status==='loaded');
    const after=await page.evaluate(()=>readingPosition());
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
    await page.evaluate(()=>{for(const id of [...openTabs])closeTab(id);});
    await page.reload(); await page.waitForFunction(()=>!document.getElementById('closed').hidden);
    assert.deepEqual(await page.evaluate(()=>reads.filter(k=>k.includes('/body/'))),[],await page.evaluate(()=>window.lastRead));
    const historyTab = page.locator('#workspace-tabs [data-tab="history"]');
    await page.locator('#ai-menu-button').click();
    assert.equal(await page.locator('#ai-menu [data-recent]').count(),0);
    assert.equal(await page.locator('#ai-recent').isDisabled(),true);
    await page.locator('#ai-menu [data-manage]').click();
    const historyRow = page.getByRole('button', {name:'打开对话：会话2', exact:true});
    await historyRow.click();
    await page.waitForFunction(() => activeView === 'chat-2');
    assert.equal(await page.locator('#composer').inputValue(), '草稿2');
    await historyTab.locator('.tab-label').click();
    await historyRow.press('Enter');
    await page.waitForFunction(() => activeView === 'chat-2');
    assert.deepEqual(await page.evaluate(() => openTabs), ['history', 'chat-2']);
    await page.evaluate(()=>{
      state.conversations.push(...Array.from({length:7},(_,i)=>({
        id:'recent-'+i,title:'最近会话'+i+'甲乙丙丁戊己庚辛壬癸😀末尾',entries:[],turns:[],draft:'保留草稿'+i,
        lastSentAt:new Date(2000000000000-i*60000).toISOString()
      })));
    });
    await page.locator('#ai-menu-button').click();
    assert.deepEqual(await page.locator('#ai-menu [data-recent]').allTextContents(),
      Array.from({length:5},(_,i)=>'最近会话'+i+'甲乙丙丁戊己庚辛壬癸…'));
    if(process.env.TEXEED_MENU_CAPTURE)await page.locator('#ai-menu').screenshot({path:process.env.TEXEED_MENU_CAPTURE});
    await page.locator('#ai-recent').hover();
    assert.equal(await page.locator('#ai-history-menu [data-recent]').count(),2);
    await page.locator('[data-recent="recent-6"]').click();
    assert.equal(await page.locator('#composer').inputValue(),'保留草稿6');
    await page.locator('#ai-menu-button').click();
    await page.locator('[data-recent="recent-1"]').click();
    assert.equal(await page.locator('#composer').inputValue(),'保留草稿1');
    assert.deepEqual(errors,[]);
    console.log('PASS five expanded 100 × 1000 conversations: 2 open bodies, position-only writes, same paragraph and offset, 0 bodies with no tabs.');
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
