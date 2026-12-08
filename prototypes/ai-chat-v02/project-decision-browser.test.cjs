'use strict';
const assert=require('node:assert/strict');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  for(const action of ['option','feedback','close','stop']){
   const page=await browser.newPage({viewport:{width:1250,height:900}});
   try{
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
    await page.evaluate(()=>{
      state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
      const c=current();c.turns=[];c.entries=[];c.draft='';c.permission='只读';renderConversation();persist();
    });
    await page.keyboard.press('Control+Alt+t');
    await page.locator('#playback-mode').selectOption('project-decision');
    await page.locator('#close-lab').click();
    await page.locator('#composer').fill('解释怎样计算周长。');
    await page.locator('#send').click();
    const dialog=page.getByRole('dialog',{name:'需要你的决定'});
    await dialog.waitFor();
    assert.equal(await dialog.locator('details').count(),0);
    assert.deepEqual(await dialog.locator('.revision-approval-choices button').allTextContents(),['逐步推导','先看例子','其他意见']);
    assert(await dialog.locator('.revision-approval-body').evaluate(el=>el===document.activeElement));
    await page.keyboard.press('Enter');await page.keyboard.press('Escape');
    assert(await dialog.isVisible());
    const id=await page.evaluate(()=>current().turns[0].id);
    if(action==='option'){
      const caption=dialog.locator('header');
      const controls=caption.locator('.revision-caption-actions button');
      assert.equal(await controls.count(),3);
      const rects=await controls.evaluateAll(items=>items.map(item=>item.getBoundingClientRect().x));
      assert(rects[0]<rects[1]&&rects[1]<rects[2]);
      await caption.click({button:'right',position:{x:150,y:10}});
      const menu=caption.getByRole('menu');
      assert(await menu.isVisible());
      assert(await menu.getByRole('menuitem',{name:'还原'}).isDisabled());
      await page.keyboard.press('Escape');assert(await menu.isHidden());
      const normal=await dialog.boundingBox();
      await caption.getByRole('button',{name:'最大化',exact:true}).click();
      assert((await dialog.boundingBox()).width>normal.width);
      await caption.getByRole('button',{name:'还原',exact:true}).click();
      assert.deepEqual(await dialog.boundingBox(),normal);
      assert(await dialog.locator('.revision-approval-body').evaluate(el=>el===document.activeElement));
    }
    assert.equal(await page.evaluate(()=>current().turns[0].answer),'');
    await page.locator('#composer').fill('这份未提交草稿必须保留');
    await dialog.locator('.revision-approval-body').focus();
    if(action==='option'){
      await page.keyboard.press('Tab');await page.keyboard.press('Tab');
      assert(await dialog.getByRole('button',{name:'先看例子'}).evaluate(el=>el===document.activeElement));
      await page.keyboard.press('Enter');
    }else if(action==='feedback'){
      const other=dialog.getByRole('button',{name:'其他意见'});
      const field=dialog.getByRole('textbox',{name:'其他意见'});
      await other.focus();
      await page.keyboard.down('Space');await page.keyboard.down('Space');
      assert(await other.evaluate(el=>el.hasAttribute('data-space-pressed')));
      assert.equal(await field.count(),0);
      await page.keyboard.press('Escape');await page.keyboard.up('Space');
      assert(await other.evaluate(el=>el===document.activeElement&&!el.hasAttribute('data-space-pressed')));
      assert.equal(await field.count(),0);
      await page.keyboard.down('Space');await page.keyboard.press('Shift+Tab');await page.keyboard.up('Space');
      assert(await other.evaluate(el=>el!==document.activeElement&&!el.hasAttribute('data-space-pressed')));
      assert.equal(await field.count(),0);
      await page.keyboard.press('Tab');await page.keyboard.down('Space');
      await page.evaluate(()=>window.dispatchEvent(new Event('blur')));
      await page.keyboard.up('Space');
      assert.equal(await field.count(),0);
      await page.keyboard.press('Space');
      assert(await field.evaluate(el=>el===document.activeElement));
      await page.keyboard.press('Control+Enter');assert(await dialog.isVisible());
      await field.fill('先给反例');await page.keyboard.press('Enter');await page.keyboard.insertText('再注明边界条件');
      await page.keyboard.press('Control+Enter');
    }else if(action==='close')await dialog.getByRole('button',{name:'关闭'}).click();
    else await page.locator('#stop').click();
    await dialog.waitFor({state:'detached'});await page.reload();
    const stored=await page.evaluate(()=>({draft:current().draft,turns:current().turns}));
    assert.equal(stored.turns.length,1);
    assert.equal(stored.turns[0].id,id);
    assert.equal(stored.draft,'这份未提交草稿必须保留');
    if(action==='stop'){
      assert.equal(stored.turns[0].endReason,'user');assert.equal(stored.turns[0].answer,'');
    }else{
      assert(stored.turns[0].answeredAt);
      assert.match(stored.turns[0].answer,{option:/采用例子路线/,feedback:/先给反例\n再注明边界条件/,close:/不代你选择/}[action]);
    }
   }finally{await page.close();}
  }
  console.log('PASS: owned decision playback, keyboard and custom feedback, close and stop, same turn and separate draft across reload');
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
