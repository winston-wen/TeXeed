'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try { ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright')); }
catch { console.log('SKIP attachment commands browser: Playwright unavailable'); process.exit(0); }

(async () => {
  const browser = await chromium.launch({
    headless: true, ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {})
  });
  try {
    const page = await browser.newPage({ viewport: { width: 850, height: 700 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
    await page.evaluate(() => { current().prototypeAttachments = []; persist(); });
    await page.reload();
    const add = page.locator('#options-button'), draft = page.locator('#composer');
    const menu = page.locator('#options'), options = menu.locator('[role=menuitem]');
    const attachments = page.locator('#attachments-button');
    const rows = page.locator('#attachments-list li');
    const result = [
      { op: 'upload', name: '上传快照.txt', data: 'snapshot' },
      { op: 'reference', name: '路径引用.txt', data: 'file reference' }
    ];
    await draft.fill('请保留这份草稿，不在选文件时发送。');
    await add.focus();
    await page.keyboard.down('Space');
    await page.keyboard.down('Space');
    assert(await menu.isHidden());
    await page.keyboard.up('Space');
    assert(await menu.isVisible());
    await page.keyboard.press('Escape');
    await page.keyboard.down('Space');
    await draft.focus();
    await page.keyboard.up('Space');
    assert(await menu.isHidden());
    await add.focus();
    await page.keyboard.press('Shift+F10');
    assert.deepEqual(await options.allTextContents(), ['上传文件','引用文件','引用文件夹','添加圈点说明','全选圈点','清理已完成圈点','刷新模型','AI 设置']);
    const frame=await menu.boundingBox(), anchor=await add.boundingBox();
    assert(Math.abs(frame.width-154)<0.05&&Math.abs(frame.height-221.92)<0.1&&Math.abs(frame.x-anchor.x-12)<0.05);
    assert.equal(await options.first().evaluate(el=>getComputedStyle(el).paddingLeft),'28px');
    for(const [i,y] of [5,30.24,55.48,85.72,110.96,136.20,166.44,191.68].entries()){
      const row=await options.nth(i).boundingBox();
      assert(Math.abs(row.y-frame.y-y)<0.08&&Math.abs(row.height-25.24)<0.05&&row.width===144);
    }
    await options.nth(3).hover();
    for (const [theme,fill,border,ink,hover] of [
      ['light','#ffffff','#d8dee4','#1f2328','#ddf4ff'],
      ['dark','#2c2525','#5b5353','#fff1f3','#4b4242']
    ]) {
      const colors=await menu.evaluate((el,theme)=>{
        document.documentElement.dataset.theme=theme;
        const box=getComputedStyle(el), hot=getComputedStyle(el.querySelector('.command-hot'));
        return [box.backgroundColor,box.borderTopColor,hot.color,hot.backgroundColor];
      }, theme);
      assert.deepEqual(colors, [fill,border,ink,hover].map(hex=>
        'rgb('+hex.slice(1).match(/../g).map(x=>parseInt(x,16)).join(', ')+')'));
    }
    await page.keyboard.press('Shift+Tab');
    assert.equal(await menu.locator('.command-hot').textContent(),'引用文件夹');
    await page.keyboard.press('ArrowDown');
    await page.keyboard.press('Space');
    assert.equal(await menu.locator('.command-hot').textContent(),'添加圈点说明');
    await page.keyboard.press('Escape');
    assert(await menu.isHidden());
    assert.equal(await page.evaluate(()=>document.activeElement.id),'options-button');
    await add.click();
    await draft.evaluate(field=>field.setSelectionRange(1,1));
    await draft.click({position:{x:200,y:20}});
    assert(await menu.isHidden());
    assert.notEqual(await draft.evaluate(field=>field.selectionStart),1);
    await add.click();
    const exposed = { position: { x: 15, y: 22 } };
    await attachments.click(exposed);
    assert(await menu.isHidden() && await page.locator('#attachments-dialog').isHidden());
    assert.equal(await page.evaluate(()=>document.activeElement.id),'attachments-button');
    await attachments.click(exposed);
    assert(await page.locator('#attachments-dialog').isVisible());
    await page.locator('#close-attachments').click();
    for (const { op, name, data } of result) {
      const chooser = page.waitForEvent('filechooser');
      await add.click();
      await page.locator('#options [data-option="' + op + '"]').click();
      const pick = await chooser;
      assert(pick.isMultiple());
      await pick.setFiles({ name, mimeType: 'text/plain', buffer: Buffer.from(data) });
    }
    await page.evaluate(() => { window.showDirectoryPicker = async () => ({ name:'只引用目录' }); });
    await add.click();
    await page.locator('#options [data-option="directory"]').click();
    await page.waitForFunction(() => document.querySelector('#attachments-button').textContent === '附件 · 3');
    await page.evaluate(() => { window.showDirectoryPicker = async () => { throw new DOMException('Cancel','AbortError'); }; });
    await add.click();
    await page.locator('#options [data-option="directory"]').click();
    assert.equal(await page.evaluate(() => document.activeElement.id), 'options-button');
    assert.equal(await draft.inputValue(), '请保留这份草稿，不在选文件时发送。');
    assert.equal(await attachments.textContent(), '附件 · 3');
    await page.reload();
    assert.equal(await draft.inputValue(), '请保留这份草稿，不在选文件时发送。');
    await attachments.click();
    assert.deepEqual(await rows.locator('span').allTextContents(), ['上传快照.txt', '路径引用.txt', '只引用目录/']);
    for (let i = 0; i < 3; i++) assert(await rows.nth(i).locator('input[type=checkbox]').isChecked());
    assert.deepEqual(await page.evaluate(() => current().prototypeAttachments.map(a => a.kind || 'upload')),
      ['upload','reference','directory']);
    await add.click();
    assert(await menu.isHidden(), 'First plus press after opening attachments only gives the plus focus');
    assert(await rows.first().isVisible());
    await add.click();
    assert(await menu.isVisible() && await rows.first().isVisible(), 'Plus should not dismiss the previously open attachments');
    await page.keyboard.press('Escape');
    await page.locator('#close-attachments').click();

    await page.evaluate(()=>{
      current().entries=[{id:'completed',title:'已完成',question:'留下历史',selected:false,state:'已完成',sources:[]},
        {id:'protected-origin',title:'追问来源',question:'保留来源',isBranchOrigin:true,selected:true,state:'已完成',sources:[]}];
      current().prototypeAttachments[0].selected=false;
      renderEntries();persist();
    });
    await add.click();
    await menu.locator('[data-option=all]').click();
    assert.equal(await page.evaluate(()=>current().prototypeAttachments[0].selected),true);
    await add.click();
    await menu.locator('[data-option=clear]').click();
    assert.deepEqual(await page.evaluate(()=>current().entries.map(entry=>entry.id)),['protected-origin']);
    await add.click();
    await menu.locator('[data-option=add]').click();
    assert.equal(await page.evaluate(()=>document.activeElement.id),'composer');
    assert.equal(await page.evaluate(()=>current().entries.at(-1).question),'');
    assert(await page.locator('#entries-dialog').isHidden());
    console.log('PASS composer attachment commands, selected folder/path metadata, cancellation and draft');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
