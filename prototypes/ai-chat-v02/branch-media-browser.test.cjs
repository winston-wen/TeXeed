'use strict';

const assert=require('node:assert/strict');
const path=require('node:path');
const {pathToFileURL}=require('node:url');
let chromium;
try {({chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright'));}
catch {console.log('SKIP branch media browser: Playwright unavailable');process.exit(0);}

(async()=>{
 const browser=await chromium.launch({headless:true,ignoreDefaultArgs:['--hide-scrollbars'],
  ...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})});
 try{
  const page=await browser.newPage({viewport:{width:876,height:727},deviceScaleFactor:2});
  const errors=[];page.on('pageerror',error=>errors.push(error.message));
  await page.route('https://texeed.fixture/*.svg',route=>{
   const [,w,h]=/\/(\d+)x(\d+)\.svg$/.exec(route.request().url());
   return route.fulfill({contentType:'image/svg+xml',body:'<svg xmlns="http://www.w3.org/2000/svg" width="'+w+'" height="'+h+'"><rect width="100%" height="100%" fill="#bb715f"/><rect x="50%" width="50%" height="100%" fill="#5380ac"/></svg>'});
  });
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');
  await page.clock.install();
  const parent=await page.evaluate(async()=>{
   const image=(w,h)=>'https://texeed.fixture/'+w+'x'+h+'.svg';
   await document.fonts.ready;
   const rows=[
    '| 字段与量块 | 内联公式 | 丙侧长字段 | 丁侧长字段 | 戊侧长字段 | 己侧最右 |',
    '| --- | --- | --- | --- | --- | --- |',
    '| 朱砂普通单元 | 青岚公式前 $x^2+y^2=1$ 青岚公式后 | '+'m'.repeat(60)+' | '+'n'.repeat(56)+' | '+'w'.repeat(58)+' | 玄武最右栏 '+'z'.repeat(42)+' |',
    '| ![表内量块]('+image(120,56)+') | 第二行公式处 | 丙末 | 丁末 | 戊末 | 己末 |'
   ];
   const answer=Array.from({length:16},(_,i)=>'原有定位段 '+i+'。').join('\n\n')+'\n\n'+rows.join('\n')+
    '\n\n'+Array.from({length:4},(_,i)=>'图前正文 '+i+'。').join('\n\n')+
    '\n\n![独立标定图片]('+image(360,156)+')\n\n'+Array.from({length:12},(_,i)=>'回源后保留的段落 '+i+'。').join('\n\n');
   state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];state.reviewAutoSeen={};
   const c=current();c.title='宽表公式与图片出处';c.draft='未发送的源会话草稿';
   c.turns=[{id:'draft-media-source',question:'测试宽表和图片',answer,sentAt:'2026-12-07T00:00:00+08:00',
    answeredAt:'2026-12-07T00:00:01+08:00',incomplete:false,segments:[]}];
   renderConversation();persist();
   return c.id;
  });
  const source=page.locator('#draft-media-source .answer'),origin=page.locator('.branch-origin-view');
  const wrap=origin.locator('.draft-origin-table'),reader=page.locator('#reader'),composer=page.locator('#composer');
  const near=(a,b,tolerance=1)=>assert(Math.abs(a-b)<tolerance,`${a} != ${b}`);
  async function branch(target, point){
   if(point)await page.mouse.click(point.x,point.y,{button:'right'});
   else {await page.evaluate(()=>getSelection().removeAllRanges());await target.click({button:'right'});}
   await page.locator('#branch-conversation').click();
   await origin.waitFor();
   return page.evaluate(()=>structuredClone(current().branchSource));
  }
  async function back(){
   await origin.locator('#branch-origin-return').click();
   assert.equal(await page.evaluate(()=>current().id),parent);
   assert.equal(await composer.inputValue(),'未发送的源会话草稿');
  }
  async function pageRight(){
   const track=wrap.locator('.reading-horizontal-rail');
   await page.waitForFunction(()=>{
    const rail=document.querySelector('.draft-origin-table .reading-horizontal-rail'),node=rail?.parentElement;
    return rail&&+rail.getAttribute('aria-valuemax')===node.scrollWidth-node.clientWidth&&+rail.getAttribute('aria-valuenow')===node.scrollLeft;
   });
   const tb=await track.boundingBox(),knob=await track.locator('i').boundingBox();
   assert(tb.x+tb.width-knob.x-knob.width>1);
   await page.mouse.click((tb.x+tb.width+knob.x+knob.width)/2,tb.y+tb.height/2);
  }
  async function protection(){
   await page.locator('#entries-button').click();
   const entries=page.locator('#entries'),row=entries.locator('.entry').first();
   await row.waitFor();
   assert.match(await row.textContent(),/追问出处/);
   assert(await row.locator('[data-remove]').isDisabled());
   assert(await row.locator('[data-select]').isChecked());
   const disclose=row.getByRole('button',{name:'查看上下文'});
   await disclose.click();
   assert(await disclose.evaluate(node=>node===document.activeElement));
   return row;
  }
  const savedTable=await branch(source.locator('td').first());
  assert.equal(savedTable.preview.kind,'table');
  assert.match(savedTable.quote,/字段与量块\r\n内联公式/);
  assert.match(savedTable.quote,/\[图片\] 表内量块/);
  assert.equal(await wrap.locator('.math').count(),1);
  assert.equal(await wrap.locator('img').getAttribute('alt'),'表内量块');
  const wide=await wrap.boundingBox(),outer=await reader.evaluate(el=>el.scrollTop);
  near(wide.x,32);near(wide.width,808);
  await pageRight();
  near(await wrap.evaluate(el=>el.scrollLeft),808);
  near(await reader.evaluate(el=>el.scrollTop),outer);
  await page.setViewportSize({width:520,height:727});
  const narrow=await wrap.boundingBox();
  near(narrow.width,452);near(await wrap.evaluate(el=>el.scrollLeft),808);
  await pageRight();
  near(await wrap.evaluate(el=>el.scrollLeft),1260);
  near(await reader.evaluate(el=>el.scrollTop),outer);
  await page.setViewportSize({width:876,height:727});
  const whole=await protection();
  assert.equal(await whole.locator('.entry-context-body').locator('img,table,.math').count(),0);
  assert.match(await whole.locator('.entry-context-body').textContent(),/青岚公式前 \$x\^2\+y\^2=1\$ 青岚公式后/);
  await page.keyboard.press('Escape');
  await back();

  const mixedCell=source.locator('tbody tr').first().locator('td').nth(1);
  await mixedCell.scrollIntoViewIfNeeded();
  const selection=await mixedCell.evaluate(cell=>{
   const range=document.createRange();range.selectNodeContents(cell);
   const sel=getSelection();sel.removeAllRanges();sel.addRange(range);
   const r=cell.querySelector('.math').getBoundingClientRect();
   return {x:r.x+r.width/2,y:r.y+r.height/2};
  });
  const mixed=await branch(mixedCell,selection);
  assert.equal(mixed.preview.kind,'selection');
  assert.equal(mixed.quote,'青岚公式前 $x^2+y^2=1$ 青岚公式后');
  assert.equal(await origin.locator('table,.equation').count(),0);
  assert.equal(await origin.locator('.math').count(),1);
  assert.doesNotMatch(await origin.textContent(),/丁末/);
  await back();

  const formula=await branch(mixedCell.locator('.math'));
  assert.equal(formula.preview.kind,'formula');
  assert.equal(await origin.locator('.equation-number').textContent(),'(1)');
  const formulaControls=await protection();
  assert.equal(await formulaControls.locator('.entry-context-body .math').count(),1);
  await page.keyboard.press('Escape');
  await back();

  for(const alt of ['表内量块','独立标定图片']){
   const target=source.locator('img[alt="'+alt+'"]');
   let overPrevious;
   if(alt==='独立标定图片'){
    await target.evaluate(img=>img.decode());
    await source.getByText('图前正文 3。',{exact:true}).scrollIntoViewIfNeeded();
    overPrevious=await target.evaluate(img=>{
     const previous=img.closest('.passage').previousElementSibling.querySelector('p').getBoundingClientRect();
     const point={x:previous.left+8,y:previous.top+previous.height/2};
     return document.elementFromPoint(point.x,point.y)===img?point:null;
    });
    assert(overPrevious,'The projected image must receive the event over the preceding paragraph');
   }
   const result=await branch(target,overPrevious);
   assert.equal(result.quote,'[图片] '+alt);
   const photo=origin.getByRole('button',{name:alt});
   assert(await photo.isVisible());
   if(alt==='独立标定图片'){
    await photo.click();
    const dialog=page.getByRole('dialog',{name:alt});
    await dialog.waitFor();
    assert(await dialog.getByRole('button',{name:'关闭图片预览'}).evaluate(el=>el===document.activeElement));
    await page.waitForFunction(()=>document.querySelector('#image-scale').textContent==='100%');
    await page.keyboard.press('+');
    assert.equal(await dialog.locator('#image-scale').textContent(),'125%');
    await dialog.getByRole('button',{name:'适应窗口'}).click();
    assert.equal(await dialog.locator('#image-scale').textContent(),'100%');
    await page.keyboard.press('Escape');
    await dialog.waitFor({state:'hidden'});
    assert(await photo.evaluate(el=>el===document.activeElement));
   }
   const pictureRef=await protection();
   assert.equal(await pictureRef.locator('.entry-context-body img').count(),0);
   assert.match(await pictureRef.locator('.entry-context-body').textContent(),new RegExp(alt));
   await page.keyboard.press('Escape');
   await back();
  }

  await page.setViewportSize({width:520,height:727});
  const sourceTable=source.locator('.table-wrap');
  const rightCell=source.locator('tbody tr').first().locator('td').last();
  const rightQuote='玄武最右栏';
  await sourceTable.scrollIntoViewIfNeeded();
  const rightPoint=await rightCell.evaluate((cell,quote)=>{
   const wrap=cell.closest('.table-wrap'),node=cell.firstChild;
   wrap.scrollLeft=wrap.scrollWidth-wrap.clientWidth;
   const range=document.createRange();
   range.setStart(node,0);range.setEnd(node,quote.length);
   const selection=getSelection();selection.removeAllRanges();selection.addRange(range);
   const box=range.getClientRects()[0],clip=wrap.getBoundingClientRect();
   const x=Math.min(box.right-1,clip.right-1);
   return {x,y:box.top+box.height/2};
  },rightQuote);
  const rightBranch=await branch(rightCell,rightPoint);
  const rightId=await page.evaluate(()=>current().id);
  assert.equal(rightBranch.quote,rightQuote);
  async function checkRightColumn(){
   const location=await rightCell.evaluate((cell,quote)=>{
    const wrap=cell.closest('.table-wrap'),range=document.createRange();
    range.setStart(cell.firstChild,0);range.setEnd(cell.firstChild,quote.length);
    const x=range.getClientRects()[0].left-wrap.getBoundingClientRect().left+wrap.scrollLeft;
    return {offset:wrap.scrollLeft,expected:Math.min(wrap.scrollWidth-wrap.clientWidth,Math.max(0,x-20))};
   },rightQuote);
   assert.ok(location.expected>0);
   near(location.offset,location.expected);
  }
  await back();
  await checkRightColumn();
  await page.evaluate(id=>openConversation(id),rightId);
  await composer.fill('最右列首问');
  await page.locator('#send').click();
  await page.clock.runFor(1800);
  await page.locator('#branch-upstream').click();
  assert.equal(await page.evaluate(()=>current().id),parent);
  assert.equal(await composer.inputValue(),'未发送的源会话草稿');
  await checkRightColumn();
  await page.setViewportSize({width:876,height:727});

  await branch(source.locator('td').first());
  await composer.fill('第一条正式问题');
  await page.locator('#send').click();
  assert.equal(await origin.count(),0,await page.locator('#status').textContent());
  assert.equal(await page.locator('[data-back-origin]').count(),0);
  assert.equal(await page.locator('#entries-button').textContent(),'引用 · 0');
  assert(await page.evaluate(()=>current().entries[0].id===current().turns[0].annotations[0].id));
  await page.clock.runFor(1800);
  await page.locator('#branch-upstream').click();
  assert.equal(await page.evaluate(()=>current().id),parent);
  assert.equal(await composer.inputValue(),'未发送的源会话草稿');
  assert.deepEqual(errors,[]);
  console.log(JSON.stringify({wide,narrow}));
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
