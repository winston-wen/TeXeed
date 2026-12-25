'use strict';
const assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});
 try{
  const page=await browser.newPage({viewport:{width:1400,height:890},colorScheme:'dark'});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  const quote='标签选取样本：Alpha beta gamma delta epsilon zeta eta theta。';
  await page.evaluate(text=>{
    const c=current();c.draft='保留未发送的草稿';$('composer').value=c.draft;c.bookmarks=[];
    c.turns=[{id:'prompt-fixture',question:'测试题',sentAt:'2026-11-03T08:00:00Z',answeredAt:'2026-11-03T08:01:00Z',answer:text,sections:{}}];
    renderTurns();persist();
  },quote);
  const active=()=>page.evaluate(()=>document.activeElement?.id||'');
  const width=async selector=>(await page.locator(selector).boundingBox()).width;
  async function verifyInput(field){
    const layout=await field.evaluate(node=>{
      const form=node.closest('form'),origin=form.getBoundingClientRect();
      return [...form.querySelectorAll('label,input,.fixed-prompt-actions button')].map(control=>{
        const r=control.getBoundingClientRect();
        return [r.x-origin.x,r.y-origin.y,r.width,r.height];
      });
    });
    const reference=require('../../tests/performance-baselines/macos-ai-name-dialogs-20261213/kuma.json').forms;
    const expected=Object.values((await field.getAttribute('id')==='rename-title'?reference.rename:reference.bookmark).roles);
    assert.equal(layout.length,expected.length);
    for(let i=0;i<layout.length;i++)for(let j=0;j<4;j++){
      assert(Math.abs(layout[i][j]-expected[i][j])<.03,JSON.stringify({layout,expected}));
    }
    const metrics=await field.evaluate(node=>{
      const style=getComputedStyle(node);
      return [node.getBoundingClientRect().height,style.paddingLeft,style.paddingTop,style.lineHeight,style.fontSize];
    });
    assert.deepEqual(metrics,[30.25,'10px','6px','16.25px','13px']);
    await field.fill('abcd');
    await field.evaluate(node=>{
      node.setSelectionRange(1,3);
      const data=new DataTransfer();data.setData('text/plain','首行\r\n次行');
      node.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,cancelable:true,bubbles:true}));
    });
    assert.equal(await field.inputValue(),'a首行d');
    assert.deepEqual(await field.evaluate(node=>[node.selectionStart,node.selectionEnd]),[1,3]);
    await field.fill('0123456789'.repeat(11)+'尾');
    assert.equal((await field.boundingBox()).width,await field.getAttribute('id')==='rename-title'?750:331);
    await field.press('Home');
    assert.equal(await field.evaluate(node=>node.selectionStart),0);
    await field.press('End');
    assert.equal(await field.evaluate(node=>node.selectionStart),111);
  }
  async function openBookmark(){
    await page.evaluate(()=>{
      const passage=document.querySelector('#prompt-fixture .answer .passage');
      const text=document.createTreeWalker(passage,NodeFilter.SHOW_TEXT).nextNode();
      const range=document.createRange();range.selectNodeContents(text);
      const selection=getSelection();selection.removeAllRanges();selection.addRange(range);
      const rect=range.getClientRects()[0];
      text.parentElement.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:rect.left+4,clientY:rect.top+rect.height/2}));
    });
    await page.locator('#bookmark-selection').click();
  }
  await openBookmark();
  const bookmark=page.locator('#bookmark-dialog'), label=bookmark.locator('#bookmark-name');
  assert.equal(await width('#bookmark-dialog'),380);
  assert.equal(await label.inputValue(),'标签选取样本：Alpha beta gamma delta epsilon ze');
  assert.deepEqual(await label.evaluate(node=>[node===document.activeElement,node.selectionStart,node.selectionEnd]),[true,0,40]);
  await page.keyboard.press('Tab');assert.equal(await active(),'bookmark-cancel');
  await page.keyboard.press('Tab');assert.equal(await active(),'bookmark-save');
  await page.keyboard.press('Shift+Tab');assert.equal(await active(),'bookmark-cancel');
  await page.keyboard.press('Shift+Tab');assert.equal(await active(),'bookmark-name');
  await verifyInput(label);
  await label.fill('   ');assert.equal(await bookmark.locator('#bookmark-save').isEnabled(),true);
  await page.keyboard.press('Enter');assert.equal(await bookmark.isVisible(),true);
  await page.keyboard.press('Escape');await bookmark.waitFor({state:'hidden'});
  await openBookmark();await label.fill('  春雨标签  ');await page.keyboard.press('Enter');
  await bookmark.waitFor({state:'hidden'});
  assert.deepEqual(await page.evaluate(()=>current().bookmarks.map(b=>[b.name,b.quote])),[['春雨标签',quote]]);
  const rename=page.locator('#rename-dialog'), title=rename.locator('#rename-title');
  await page.locator('#workspace-tabs [data-tab][aria-selected="true"] .tab-label').dblclick();
  await verifyInput(title);
  await title.fill('x'.repeat(80));assert.equal(await width('#rename-dialog'),595);
  await title.fill('春'.repeat(80));assert.equal(await width('#rename-dialog'),1115);
  await title.fill('春雨对话');assert.equal(await width('#rename-dialog'),333);
  await page.keyboard.press('Enter');await rename.waitFor({state:'hidden'});
  await page.evaluate(()=>$('ai-settings').click());
  const removal=page.locator('[data-id="team"][data-action="remove"]');
  const count=await page.locator('#connection-list [data-action="remove"]').count();
  const confirm=page.locator('#workspace-delete-dialog');
  await removal.click();assert.equal(await width('#workspace-delete-dialog'),383);
  assert.equal(await active(),'workspace-delete-cancel');
  await page.keyboard.press('Enter');await confirm.waitFor({state:'hidden'});
  assert.equal(await page.locator('#connection-list [data-action="remove"]').count(),count);
  assert.equal(await removal.evaluate(node=>node===document.activeElement),true);
  await removal.click();await page.keyboard.press('Escape');await confirm.waitFor({state:'hidden'});
  assert.equal(await page.locator('#connection-list [data-action="remove"]').count(),count);
  await removal.click();await page.keyboard.press('Tab');await page.keyboard.press('Enter');await confirm.waitFor({state:'hidden'});
  assert.equal(await page.locator('#connection-list [data-action="remove"]').count(),count-1);
  await page.reload();
  assert.equal(await page.evaluate(()=>current().title),'春雨对话');
  assert.equal(await page.evaluate(()=>current().draft),'保留未发送的草稿');
  assert.equal(await page.evaluate(()=>current().bookmarks[0].name),'春雨标签');
  console.log('PASS AI compact prompts: widths, focus cycles, validation, draft/anchor persistence and safe default');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
