'use strict';
const assert = require('node:assert/strict');
const {resolve} = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async()=>{
 const browser=await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});
 try{
  const page=await browser.newPage({viewport:{width:1100,height:820}});
  const errors=[];page.on('pageerror',error=>errors.push(error.message));
  await page.goto(pathToFileURL(resolve(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   const c=current();
   c.draft='保留未发草稿';
   c.turns=[{id:'source',question:'旧版来源',answer:'新版只显示这句话。',
     readingRevisions:[{id:'saved',author:'用户',rows:[{id:'saved-row',level:0,parts:['新版只显示这句话。']}]}]},
     {id:'reply',question:'历史批注',answer:'合成回执。',annotations:[
        {quote:'旧句写道，春雨沿着旧河岸缓慢落下。', citation:{turnId:'source',rowId:'legacy-text'}},
        {quote:'旧式的前文 $x+1$ 后面仍有普通中文。', citation:{turnId:'source',rowId:'legacy-inline'}},
        {quote:String.raw`$$\frac{a}{b}=2\tag{1}$$`, citation:{turnId:'source',rowId:'legacy-display',
          previewParts:[{kind:'formula',text:String.raw`\frac{a}{b}=2`,display:true}]}},
        {quote:'旧插图蓝方块', citation:{turnId:'source',rowId:'legacy-image',previewKind:'image',previewImageUri:'unread.png'}}
      ].map((entry,i)=>({...entry,id:'legacy-'+i,question:''}))}];
   renderConversation();persist();
  });
  const links=page.locator('.source-updated');
  assert.equal(await links.count(),4);
  const windows=page.locator('.captured-excerpt-window[open]');
  await links.first().click();
  const body=windows.first().locator('.captured-excerpt-body');
  assert.deepEqual(await windows.first().evaluate(node=>{
   const a=node.getBoundingClientRect(),b=node.querySelector('article').getBoundingClientRect();
   return [a.width,a.height,b.x-a.x,b.y-a.y,b.width,b.height,document.activeElement===node];
  }),[680,400,6.5,29,667,364.5,true]);
  await page.keyboard.press('Tab');
  assert.equal(await body.evaluate(node=>document.activeElement===node),true);
  await page.keyboard.press('Shift+Tab');await page.keyboard.press('Escape');
  assert.equal(await body.evaluate(node=>document.activeElement===node),true);
  await links.nth(1).evaluate(element=>element.click());
  await links.nth(2).evaluate(element=>element.click());
  await links.nth(3).evaluate(element=>element.click());
  assert.equal(await windows.count(),4);
  assert.equal(await windows.nth(1).locator('.math').getAttribute('data-tex'),'x+1');
  assert.equal(await windows.nth(1).locator('.captured-excerpt-body').evaluate(node=>{
   const range=document.createRange(), selection=window.getSelection(), clipboardData=new DataTransfer();
   range.selectNodeContents(node);selection.removeAllRanges();selection.addRange(range);
   node.dispatchEvent(new ClipboardEvent('copy',{clipboardData,bubbles:true,cancelable:true}));
   selection.removeAllRanges();
   return clipboardData.getData('text/plain');
  }),'旧式的前文 $x+1$ 后面仍有普通中文。');
  assert.equal(await windows.nth(2).locator('.math').getAttribute('data-tex'),String.raw`\frac{a}{b}=2`);
  assert.equal(await windows.nth(2).locator('.equation-number').count(),0);
  assert.equal(await windows.nth(3).locator('.captured-excerpt-body').textContent(),'旧插图蓝方块');
  assert.equal(await windows.nth(3).locator('.captured-excerpt-body img').count(),0);
  assert.equal(await windows.locator('.history-version-picker').count(),0);
  for(let i=3;i>=0;i--)await windows.nth(i).getByRole('button',{name:'关闭'}).click();
  assert.equal(await links.first().evaluate(node=>document.activeElement===node),true);
  const history=page.locator('.revision-history-window[open]');
  const historyPicker=history.locator('.history-version-picker');
  const openHistory=async()=>{
   await page.locator('#source .answer').click({button:'right',position:{x:3,y:5}});
   await page.getByRole('menuitem',{name:'编辑历史',exact:true}).click({position:{x:10,y:8}});
  };
  for(const historyFirst of [true,false]){
   if(historyFirst){
    await openHistory();
    await historyPicker.focus();
    await page.keyboard.press('F4');
    await links.first().evaluate(node=>{
     node.dispatchEvent(new MouseEvent('mousedown',{bubbles:true}));
     node.focus();
     node.click();
    });
    await windows.first().getByRole('button',{name:'关闭'}).click();
    await page.waitForFunction(()=>document.activeElement?.matches('.history-version-picker'));
    assert.equal(await historyPicker.getAttribute('data-version'),'1');
    await history.getByRole('button',{name:'关闭'}).click();
   }else{
    await links.first().click();
    await body.focus();
    await openHistory();
    await history.getByRole('button',{name:'关闭'}).click();
    await page.waitForFunction(()=>document.activeElement?.matches('.captured-excerpt-body'));
    await windows.first().getByRole('button',{name:'关闭'}).click();
   }
   await page.locator('.revision-history-window').waitFor({state:'detached'});
   await page.locator('.captured-excerpt-window').first().waitFor({state:'detached'});
   const ownerFocus=historyFirst?links.first():page.locator('#reader');
   const focused=await ownerFocus.evaluate(node=>[node===document.activeElement,document.activeElement.outerHTML.slice(0,160)]);
   assert.equal(focused[0],true,`owner focus after ${historyFirst?'history first':'excerpt first'}: ${focused[1]}`);
  }
  await page.reload();
  assert.equal(await links.count(),4);
  assert.equal(await page.locator('#composer').inputValue(),'保留未发草稿');
  assert.deepEqual(errors,[]);
  console.log('PASS four literal old quotes through the rendered receipt, modeless focus and draft retention');
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
