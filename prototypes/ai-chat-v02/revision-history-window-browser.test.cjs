'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const {picker} = require('./history-picker-test.cjs');

(async () => {
  const browser = await chromium.launch({headless:true, executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const page = await browser.newPage({viewport:{width:1150,height:900}});
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
    await page.evaluate(()=>{
      const history=current();
      const source=Array.from({length:35},(_,i)=>'原答第'+(i+1)+'段，供测试历史窗口内外的滚动。').join('\n\n');
      const date='2026-12-07T03:45:08Z';
      history.draft='保留草稿';
      history.turns=[{id:'case',question:'历史窗口',answer:source,answeredAt:date,
        readingRevisions:[
          {id:'user-history',author:'用户',at:date,rows:[{id:'user-0',level:0,parts:['用户历史版本。']}]},
          {id:'ai-history',author:'AI',at:date,rows:Array.from({length:45},(_,i)=>({id:'saved-'+i,level:0,parts:['最新历史版本，第 '+(i+1)+' 段。']}))},
        ]},{id:'case-second',question:'第二扇历史窗口',answer:'# 第二轮原答标题\n\n第二轮原答。',answeredAt:date,
        readingRevisions:[
          {id:'second-user',author:'用户',at:date,rows:[{id:'second-0',level:0,parts:['第二轮用户版本。']}]},
          {id:'second-ai',author:'AI',at:date,rows:[{id:'second-1',level:0,parts:['第二轮 AI 最新版本。']}]},
        ]}];
      renderConversation();
    });
    async function openFromFooter(turn='case'){
      await page.locator('#'+turn+' .turn-footer').click({button:'right',position:{x:3,y:5}});
      await page.getByRole('menuitem',{name:'编辑历史',exact:true}).click({position:{x:10,y:8}});
    }
    await openFromFooter();
    const windows=page.getByRole('dialog',{name:'本轮版本历史'});
    const first=windows.first(),selector=picker(first),article=first.locator('article');
    const geometry=await first.evaluate(node=>{
      const r=node.getBoundingClientRect(),rel=element=>{
        const d=element.getBoundingClientRect();return [d.x-r.x,d.y-r.y,d.width,d.height];
      };
      return {size:[r.width,r.height],picker:rel(node.querySelector('[role=combobox]')),
        body:rel(node.querySelector('article')),modal:node.matches(':modal'),focused:document.activeElement===node};
    });
    assert.deepEqual(geometry.size,[720,560]);
    assert.equal(geometry.modal,false);assert.equal(geometry.focused,true);
    assert.equal(geometry.picker[0],22.5);assert.equal(geometry.picker[1],45);assert.equal(geometry.picker[2],675);
    assert.ok(Math.abs(geometry.picker[3]-23.29)<.051);
    assert.ok(Math.abs(geometry.body[1]-78.29)<.051);
    assert.ok(Math.abs(geometry.body[3]-459.21)<.051);
    await page.keyboard.press('Tab');
    assert.equal(await selector.evaluate(node=>node===document.activeElement),true);
    await page.keyboard.press('F4');
    const list=first.getByRole('listbox');
    const options=list.getByRole('option');
    assert.deepEqual((await options.allTextContents()).map(s=>s.split('　').at(-1)),['AI','用户','原答 · AI']);
    assert.ok(Math.abs((await list.boundingBox()).height-83.87)<.051);
    await page.keyboard.press('ArrowDown');
    assert.equal(await selector.getAttribute('data-version'),'2');
    await page.keyboard.press('Escape');
    assert.equal(await selector.getAttribute('aria-expanded'),'false');
    assert.equal(await selector.getAttribute('data-version'),'2');
    await page.keyboard.press('Escape');
    assert.ok(await first.isVisible(),'Escape on the closed chooser must not close history');
    await article.evaluate(node=>node.scrollTop=160);
    await page.keyboard.press('F4');
    await page.keyboard.press('ArrowDown');
    await page.keyboard.press('Enter');
    assert.equal(await selector.getAttribute('data-version'),'1');
    assert.equal(await article.evaluate(node=>node.scrollTop),0);
    assert.match(await article.innerText(),/用户历史版本/);
    await page.keyboard.press('Tab');
    assert(await article.evaluate(node=>document.activeElement===node));
    await selector.focus();
    await page.keyboard.press('Shift+Tab');
    assert(await article.evaluate(node=>document.activeElement===node));
    await selector.focus();
    await page.keyboard.press('Space');
    assert.equal(await selector.getAttribute('aria-expanded'),'false');
    await page.keyboard.press('Alt+ArrowUp');
    await page.keyboard.press('End');
    await page.keyboard.press('Tab');
    assert(await options.first().evaluate(node=>document.activeElement===node));
    assert(await options.last().evaluate(node=>node.classList.contains('highlighted')));
    await page.keyboard.press('Enter');
    assert.equal(await selector.getAttribute('data-version'),'0');
    await page.keyboard.press('Escape');
    assert.equal(await selector.getAttribute('data-version'),'2');
    await page.keyboard.press('End');
    assert.equal(await selector.getAttribute('data-version'),'0');
    await page.keyboard.press('Home');
    await page.keyboard.press('ArrowDown');
    assert.equal(await selector.getAttribute('data-version'),'1');
    await page.locator('#composer').click();
    assert.equal(await page.locator('#composer').evaluate(node=>node===document.activeElement),true);
    assert.ok(await first.isVisible(),'Owner clicks are available while the modeless window remains');
    await openFromFooter('case-second');
    assert.equal(await windows.count(),2);
    const second=windows.last();
    assert.equal(await picker(second).getAttribute('data-version'),'2');
    assert.equal(await selector.getAttribute('data-version'),'1');
    assert.equal(await second.locator('h2').textContent(),'第 2 轮 · 编辑历史');
    assert.equal(await second.evaluate(node=>document.activeElement===node),true);
    const sourceConversation=await page.evaluate(()=>current().id);
    await page.evaluate(()=>newConversation());
    assert.equal(await windows.count(),2);
    await picker(second).focus();
    await page.keyboard.press('End');
    assert.equal(await second.locator('h1 .revision-number').textContent(),'[2:1] ');
    await second.getByRole('button',{name:'关闭'}).click();
    assert.equal(await windows.count(),1);
    await page.waitForFunction(()=>document.activeElement?.matches('.revision-history-window[open]'));
    assert.equal(await first.evaluate(node=>node===document.activeElement),true);
    await first.getByRole('button',{name:'关闭'}).click();
    await page.evaluate(id=>openConversation(id),sourceConversation);
    assert.equal(await page.locator('#composer').inputValue(),'保留草稿');
    await page.evaluate(()=>{
      const turn=current().turns[0];
      turn.readingRevisions=Array.from({length:47},(_,i)=>({id:'long-'+i,author:'用户',
        at:new Date(Date.UTC(2026,11,9,0,0,i)).toISOString(),rows:[{id:'r'+i,level:0,parts:['保存版本 '+i]}]}));
      renderConversation();
    });
    await openFromFooter();
    await selector.focus();
    await page.keyboard.press('End');
    await page.keyboard.press('F4');
    assert.equal(await options.count(),48);
    assert.ok(Math.abs((await list.boundingBox()).height-320)<.05);
    const logicalTop=()=>list.evaluate(node=>node.scrollTop/27.29);
    assert.ok(Math.abs(await logicalTop()-37)<.03,'最后一项完全显示在逻辑滚动末尾');
    await options.nth(24).click();
    await page.keyboard.press('F4');
    assert.ok(Math.abs(await logicalTop()-24)<.03,'当前版本对齐列表顶部');
    await page.keyboard.press('PageDown');
    await page.waitForFunction(()=>document.activeElement?.dataset.version==='13');
    await page.keyboard.press('PageUp');
    await page.waitForFunction(()=>document.activeElement?.dataset.version==='23');
    assert.equal(await selector.getAttribute('data-version'),'23');
    console.log('PASS history: client geometry, modeless owner, independent windows, pending keys, focus and draft.');
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
