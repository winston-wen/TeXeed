'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({headless:true});
  try {
    const page = await browser.newPage({viewport:{width:1440,height:900}});
    const target = pathToFileURL(path.join(__dirname,'index.html')).href;
    await page.goto(target + '?preview=pdf-pins&test=1');
    const a = page.getByRole('region',{name:'a.pdf'});
    const b = page.getByRole('region',{name:'b.pdf'});
    const first = a.getByRole('button',{name:'编辑批注 1'});
    const second = b.getByRole('button',{name:'编辑批注 2'});
    assert(await first.isVisible() && await second.isVisible());
    assert.equal(await a.locator('[data-pdf-pin]').count(),1);
    assert.equal(await b.locator('[data-pdf-pin]').count(),1);

    const before = await first.boundingBox();
    const other = await second.boundingBox();
    await a.getByRole('button',{name:'放大'}).click();
    assert.match(await a.locator('output').textContent(), /84%/);
    assert((await first.boundingBox()).y > before.y);
    assert.deepEqual(await second.boundingBox(),other);
    await a.getByRole('button',{name:'下一页'}).click();
    assert.equal(await first.count(),0);
    assert(await second.isVisible());
    await a.getByRole('button',{name:'上一页'}).click();

    await first.click();
    const input = page.getByRole('textbox',{name:'原位批注内容'});
    assert.deepEqual(await input.evaluate(el=>[el.value,document.activeElement===el,el.selectionStart]),['甲区原稿',true,4]);
    await input.press('Escape');
    assert.equal(await input.evaluate(el=>el===document.activeElement),true);
    const popupBox=await page.locator('#annotation-editor').boundingBox();
    assert.equal(popupBox.width,340);
    assert.equal((await page.locator('#send-annotation').boundingBox()).width,54);
    await page.keyboard.insertText('续');
    await b.getByRole('button',{name:'放大'}).click();
    assert(await input.isVisible());
    assert.equal(await input.inputValue(),'甲区原稿续');
    await a.getByRole('button',{name:'缩小'}).click();
    assert(await input.isHidden());
    await first.click();
    assert.equal(await input.inputValue(),'甲区原稿续');
    await page.keyboard.press('Control+Enter');
    assert(await input.isHidden());
    assert.equal(await page.locator('#composer').inputValue(),'保留主草稿');
    await page.reload();
    await first.click();
    assert.equal(await input.inputValue(),'甲区原稿续');
    await page.keyboard.press('Control+Enter');
    await second.click();
    assert.equal(await input.inputValue(),'乙区原稿');
    assert.equal(await page.locator('#composer').inputValue(),'保留主草稿');
    await page.keyboard.press('Control+Enter');
    await page.evaluate(()=>{
      const target={id:'background',title:'后台',draft:'另一份草稿',turns:[],entries:[{...current().entries[0],id:'other-note',question:'后台原稿',number:3}]};
      state.conversations.push(target);openTabs.push(target.id);
      openEditor('other-note',target);
    });
    await page.keyboard.insertText('续');
    await page.keyboard.press('Control+Enter');
    assert.equal(await first.count(),0);
    await a.getByRole('button',{name:'编辑批注 3'}).click();
    assert.equal(await input.inputValue(),'后台原稿续');
    assert.deepEqual(await page.evaluate(()=>[current().id,current().draft,documentAnnotationTarget().id,documentAnnotationTarget().draft]),
      ['pdf-pins','保留主草稿','background','另一份草稿']);
    await page.keyboard.press('Control+Enter');
    await page.reload();
    assert.deepEqual(await page.evaluate(()=>[current().id,documentAnnotationTarget().id]),['pdf-pins','background']);
    await page.evaluate(()=>closeTab('background'));
    assert.equal(await first.count(),1);
    assert.equal(await page.evaluate(()=>documentAnnotationTarget().id),'pdf-pins');
    console.log('PASS PDF preview pins follow the local page and zoom, reopening and saving the same draft.');
  } finally {
    await browser.close();
  }
})().catch(error=>{console.error(error);process.exitCode=1;});
