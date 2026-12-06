'use strict';
const assert=require('node:assert/strict'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');

(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
 try{
  const page=await browser.newPage({viewport:{width:876,height:809}});
  await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1');
  await page.evaluate(()=>{
   const branch=(id,title,parent)=>({id,title,draft:'保留 '+title,entries:[],next:1,
    turns:[{id:id+'-turn',question:'测试提问',answer:('本段用于导航。'+title+'的独立可定位标记。\n\n').repeat(23)}],
    ...(parent?{branchSource:{parentId:parent,turn:parent+'-turn',block:parent+'-turn-p0',
      quote:(parent==='root'?'关系根':'中间分支')+'的独立可定位标记。'}}:{})});
   state.conversations=[branch('isolated','孤立根'),branch('root','关系根'),
     branch('middle','中间分支','root'),branch('leaf','末级分支','middle')];
   openConversation('isolated');
  });
  const upstream=page.locator('#branch-upstream'),downstream=page.locator('#branch-downstream'),map=page.locator('#branch-relations');
  const active=()=>page.evaluate(()=>state.active);
  const focus=()=>page.evaluate(()=>document.activeElement.id||document.activeElement.tagName);
  const geometry=()=>page.evaluate(()=>{
   const pane=document.querySelector('#chat').getBoundingClientRect(),box=id=>{
    const r=document.getElementById(id).getBoundingClientRect();
    return [r.x-pane.x,r.y-pane.y,r.width,r.height];
   };
   return {bar:box('branch-toolbar'),menu:box('branch-relations'),up:box('branch-upstream'),
           down:box('branch-downstream'),reader:box('reader')};
  });
  const before=await geometry(),close=(a,b)=>Math.abs(a-b)<.07;
  for(const [key,expected] of Object.entries({
   bar:[20,7,842,25.29],menu:[789,7,70,25.29],up:[23,7,79.70,25.29],down:[111.70,7,79.70,25.29]
  }))assert.ok(before[key].every((x,i)=>close(x,expected[i])),JSON.stringify(before));
  assert.ok(close(before.reader[1],39.29),JSON.stringify(before));
  assert.ok(await upstream.isDisabled()&&await downstream.isDisabled()&&await map.isEnabled());
  await page.evaluate(()=>openConversation('root'));
  assert.ok(await upstream.isDisabled()&&await downstream.isEnabled());
  assert.deepEqual(await geometry(),before);
  await downstream.click();
  const menu=page.locator('#branch-children');
  assert.equal(await menu.getByRole('menuitem').count(),1);
  assert.equal(await focus(),'branch-downstream');
  await page.keyboard.press('Escape');
  assert.ok(await menu.isVisible());assert.equal(await focus(),'branch-downstream');
  const one=await menu.boundingBox();
  assert.ok(close(one.width,118)&&close(one.height,35.24),JSON.stringify(one));
  await page.keyboard.press('ArrowDown');
  assert.equal(await page.evaluate(()=>document.activeElement.textContent),'中间分支');
  await page.keyboard.press('Escape');
  assert.ok(await menu.isHidden());assert.equal(await focus(),'branch-downstream');
  await downstream.click();
  await menu.getByRole('menuitem',{name:'中间分支'}).click();
  assert.equal(await active(),'middle');assert.equal(await focus(),'MAIN');
  assert.ok(await upstream.isEnabled()&&await downstream.isEnabled());
  assert.deepEqual(await geometry(),before);
  await upstream.click();assert.equal(await active(),'root');assert.equal(await focus(),'MAIN');
  await map.click();
  assert.equal(await focus(),'MAIN');
  assert.ok(await page.locator('#chat').isHidden());
  const graph=page.locator('#relation-canvas');
  const leaf=graph.getByRole('button',{name:'末级分支'});
  await leaf.click();assert.ok(await graph.isVisible());assert.equal(await focus(),'relation-canvas');
  await leaf.dblclick();assert.equal(await active(),'leaf');assert.equal(await focus(),'MAIN');
  assert.ok(await upstream.isEnabled()&&await downstream.isDisabled());
  const branch=await geometry();
  await page.keyboard.press('Control+f');
  const open=await geometry();
  assert.deepEqual(open.bar,before.bar);
  assert.ok(close(open.reader[1]-branch.reader[1],38.25));
  assert.equal(await focus(),'search-input');
  await page.keyboard.press('Escape');assert.deepEqual(await geometry(),branch);assert.equal(await focus(),'composer');
  assert.equal(await page.locator('#composer').inputValue(),'保留 末级分支');
  await page.locator('#chat').evaluate(node=>{node.style.width='240px';});
  const narrow=await geometry();
  assert.ok(narrow.down[0]+narrow.down[2]<=narrow.menu[0]-8.5,JSON.stringify(narrow));
  await page.locator('#chat').evaluate(node=>{node.style.removeProperty('width');});
  assert.deepEqual(await geometry(),branch);
  const cyclic=await page.evaluate(()=>TeXeedBranchNavigation.layout([
   {id:'a',title:'甲',branchSource:{parentId:'b'}},{id:'b',title:'乙',branchSource:{parentId:'a'}},
   {id:'other',title:'不连通'}],'a'));
  assert.deepEqual(cyclic.rows.map(x=>x.id),['a','b']);assert.equal(cyclic.paths.length,2);
  console.log(JSON.stringify({before,search:open,states:['isolated','root','middle','leaf'],cyclic:cyclic.rows.length}));
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
