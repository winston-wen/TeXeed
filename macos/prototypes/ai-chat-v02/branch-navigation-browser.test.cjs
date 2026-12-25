'use strict';
const assert=require('node:assert/strict'),path=require('node:path');
const {pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const relationFixture=require('../../tests/performance-fixtures/ai-conversation-graph.json');

(async()=>{
 const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH,ignoreDefaultArgs:['--hide-scrollbars']});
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
           down:box('branch-downstream'),reader:box('reader'),shell:box('reading-shell'),find:box('search'),query:box('search-input')};
  });
  const before=await geometry(),close=(a,b)=>Math.abs(a-b)<.07;
  for(const [key,expected] of Object.entries({
   bar:[20,7,842,25.29],menu:[789,7,70,25.29],up:[23,7,79.70,25.29],down:[111.70,7,79.70,25.29]
  }))assert.ok(before[key].every((x,i)=>close(x,expected[i])),JSON.stringify(before));
  assert.ok([8,35.29,868].every((v,i)=>close(before.shell[i],v)),JSON.stringify(before));
  assert.ok([8,39.29,868].every((v,i)=>close(before.reader[i],v)),JSON.stringify(before));
  assert.equal(await page.locator('#reader').evaluate(node=>node.clientWidth),854);
  assert.ok(await upstream.isDisabled()&&await downstream.isDisabled()&&await map.isEnabled());
  for(const button of [upstream,downstream,map]){
   const rect=await button.evaluate(b=>{
    const text=b.querySelector('span').getBoundingClientRect(),box=b.getBoundingClientRect();
    return [text.x-box.x,text.y-box.y,text.height];
   });
   assert.ok(rect.every((v,i)=>close(v,[9,4,17.29][i])),JSON.stringify(rect));
  }
  const original=await page.evaluate(()=>document.documentElement.dataset.theme);
  for(const [theme,ink,hover] of [['dark','rgb(255, 241, 243)','rgb(75, 66, 66)'],['light','rgb(31, 35, 40)','rgb(221, 244, 255)']]){
   await page.evaluate(theme=>document.documentElement.dataset.theme=theme,theme);
   await map.hover();
   assert.deepEqual(await map.evaluate(n=>[getComputedStyle(n).color,getComputedStyle(n).backgroundColor]),[ink,hover]);
   assert.equal(await upstream.evaluate(n=>getComputedStyle(n).opacity),'0.4');
   assert.deepEqual(await geometry(),before);
  }
  await page.evaluate(theme=>{if(theme)document.documentElement.dataset.theme=theme;else delete document.documentElement.dataset.theme;},original);
  for(const [width,expected] of [[860,79.70],[380,79.70],[300,79.70],[260,58.30],[200,0]]){
   await page.locator('#branch-toolbar').evaluate((bar,width)=>bar.style.width=(width-34)+'px',width);
   const rect=await geometry();
   assert.ok(close(rect.down[2],expected)&&close(rect.menu[0],width-87),JSON.stringify(rect));
  }
  await page.locator('#branch-toolbar').evaluate(bar=>bar.style.width='');
  await page.evaluate(()=>openConversation('root'));
  assert.ok(await upstream.isDisabled()&&await downstream.isEnabled());
  assert.deepEqual(await geometry(),before);
  for(const [title,width] of [['子',82],['字'.repeat(35),490],['字'.repeat(300),876]]){
   await page.evaluate(title=>state.conversations.find(c=>c.id==='middle').title=title,title);
   await downstream.click();
   const rect=await page.locator('#branch-children').boundingBox();
   assert.ok(close(rect.width,width),JSON.stringify(rect));
   assert.equal(await page.getByRole('menuitem').first().getAttribute('title'),title);
   if(width===876)assert.equal(rect.x,0);
   await downstream.click();
  }
  await page.evaluate(()=>state.conversations.find(c=>c.id==='middle').title='中间分支');
  await page.evaluate(()=>state.conversations.push({id:'aux',title:'辅助分支',branchSource:{parentId:'root'}}));
  await downstream.click();
  for(const [key,index] of [['Tab',0],['Tab',1],['Home',1],['End',1],['Space',1],['Tab',0],['Shift+Tab',1],['ArrowDown',0]]){
   await page.keyboard.press(key);
   assert.equal(await page.evaluate(()=>[...document.querySelector('#branch-children').children].indexOf(document.activeElement)),index,key);
  }
  const options=page.locator('#branch-children [role=menuitem]');
  await options.nth(1).hover();
  assert.ok(await options.nth(1).evaluate(n=>document.activeElement===n));
  await page.keyboard.press('ArrowUp');
  assert.ok(await options.first().evaluate(n=>document.activeElement===n));
  assert.equal(await options.nth(1).evaluate(n=>getComputedStyle(n).backgroundColor),'rgba(0, 0, 0, 0)');
  await page.keyboard.press('Escape');
  await page.evaluate(()=>state.conversations.pop());
  await page.evaluate(()=>state.conversations.push(...Array.from({length:59},(_,i)=>({id:'many'+i,title:'下游',branchSource:{parentId:'root'}}))));
  await downstream.click();
  const longMenu=page.locator('#branch-children');
  assert.deepEqual(await longMenu.evaluate(n=>[n.offsetHeight,n.clientHeight,n.offsetWidth-n.clientWidth]),[570,560,24]);
  await longMenu.evaluate(n=>n.dispatchEvent(new WheelEvent('wheel',{deltaMode:1,deltaY:1,cancelable:true})));
  assert.equal(await longMenu.evaluate(n=>n.scrollTop),48);
  await page.keyboard.press('ArrowUp');
  assert.ok(await longMenu.evaluate(n=>document.activeElement===n.lastElementChild&&Math.abs(n.scrollHeight-n.clientHeight-n.scrollTop)<=1));
  await page.keyboard.press('ArrowDown');
  assert.ok(await longMenu.evaluate(n=>document.activeElement===n.firstElementChild&&n.scrollTop===0));
  await page.keyboard.press('Escape');
  await page.evaluate(()=>state.conversations.splice(-59));
  await map.focus();
  await page.keyboard.press('Tab');
  assert.equal(await focus(),'branch-downstream');
  const ring=await downstream.locator('.nav-focus').boundingBox(),button=await downstream.boundingBox();
  assert.ok(close(ring.x-button.x,2)&&close(ring.y-button.y,2)&&close(ring.width,button.width-4));
  const menu=page.locator('#branch-children');
  await page.keyboard.down('Space');
  assert.ok(await menu.isHidden());
  await map.focus();
  await page.keyboard.up('Space');
  assert.ok(await menu.isHidden());
  await downstream.focus();
  await page.keyboard.down('Space');
  assert.ok(await menu.isHidden());
  await page.keyboard.up('Space');
  assert.ok(await menu.isVisible());
  await downstream.click();
  await page.keyboard.down('Enter');
  assert.ok(await menu.isVisible());
  await page.keyboard.down('Enter');
  assert.ok(await menu.isVisible());
  await page.keyboard.up('Enter');
  assert.equal(await menu.getByRole('menuitem').count(),1);
  assert.equal(await focus(),'branch-downstream');
  await page.keyboard.press('Escape');
  assert.ok(await menu.isVisible());assert.equal(await focus(),'branch-downstream');
  const one=await menu.boundingBox();
  assert.deepEqual(await menu.getByRole('menuitem').evaluate(n=>{
   const css=getComputedStyle(n);
   return [css.paddingLeft,css.paddingTop,css.lineHeight,css.textOverflow,css.cursor];
  }),['28px','5px','15.24px','clip','default']);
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
  assert.ok([20,35.29,842,30.25].every((v,i)=>close(open.find[i],v)),JSON.stringify(open));
  assert.ok(close(open.query[0],20)&&close(open.query[1],35.29)&&close(open.query[3],30.25));
  assert.ok(close(open.reader[1]-branch.reader[1],38.25));
  assert.ok(close(branch.reader[3]-open.reader[3],38.25));
  assert.equal(await focus(),'search-input');
  await page.keyboard.press('Escape');assert.deepEqual(await geometry(),branch);assert.equal(await focus(),'composer');
  assert.equal(await page.locator('#composer').inputValue(),'保留 末级分支');
  await page.locator('#chat').evaluate(node=>{node.style.width='240px';});
  await page.waitForSelector('.composer-toolbar[data-compact]');
  const narrow=await geometry();
  assert.ok(close(narrow.down[0]+narrow.down[2],narrow.menu[0]-3),JSON.stringify(narrow));
  await page.locator('#chat').evaluate(node=>{node.style.removeProperty('width');});
  await page.waitForSelector('.composer-toolbar:not([data-compact])');
  assert.deepEqual(await geometry(),branch);
  await page.evaluate(()=>{
   state.conversations.push({id:'empty',title:'无轮次',draft:'保留无轮次',entries:[],turns:[],next:1});
   openConversation('empty');
  });
  await map.focus();
  for(const [key,id] of [['Tab','bookmark-ball'],['Tab','reader'],['Shift+Tab','bookmark-ball'],['Shift+Tab','branch-relations'],
   ['Tab','bookmark-ball'],['Tab','reader'],['Tab','composer']]){
   await page.keyboard.press(key);assert.equal(await focus(),id);
  }
  assert.equal(await page.locator('#composer').inputValue(),'保留无轮次');
  const ball=await page.locator('#bookmark-ball').boundingBox(),chat=await page.locator('#chat').boundingBox();
  assert.ok(close(ball.x-chat.x,3+.98*(chat.width-36))&&close(ball.y-chat.y,35.29+.45*(chat.height-35.29-36)),JSON.stringify({ball,chat}));
  for(const width of [380,876,20,876]){
   await page.locator('#chat').evaluate((n,width)=>n.style.width=width+'px',width);
   await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));
   if(width>=380)assert.ok(close((await page.locator('#bookmark-ball').boundingBox()).x-chat.x,347));
  }
  await page.evaluate(()=>{openConversation('root');openConversation('empty');});
  await page.waitForFunction(()=>Math.abs(parseFloat(document.querySelector('#bookmark-ball').style.left)-826.2)<.1);
  const fan=await page.evaluate(()=>TeXeedBranchNavigation.layout([
   {id:'a',title:'甲'},{id:'b',title:'乙',branchSource:{parentId:'a'}},
   {id:'c',title:'丙',branchSource:{parentId:'a'}}],'a'));
  assert.equal(fan.paths.join('').match(/V/g).length,1);
  assert.ok(fan.paths.join('').includes('M74,51V207'));
  const cyclic=await page.evaluate(()=>TeXeedBranchNavigation.layout([
   {id:'a',title:'甲',branchSource:{parentId:'b'}},{id:'b',title:'乙',branchSource:{parentId:'a'}},
   {id:'other',title:'不连通'}],'a'));
  assert.deepEqual(cyclic.rows.map(x=>x.id),['a','b']);assert.equal(cyclic.paths.length,2);
  await page.evaluate(fixture=>{
   state.conversations=fixture.map(({parent,...node})=>({...node,turns:[],entries:[],next:1,
    ...(parent?{branchSource:{parentId:parent}}:{})}));
   openConversation('root');
  },relationFixture);
  await map.click();
  const graphLayout=()=>page.locator('#relations-view').evaluate(view=>{
   const scroll=view.querySelector('.relation-scroll'),origin=view.getBoundingClientRect();
   const box=element=>{
    const bounds=element.getBoundingClientRect();
    return [bounds.x-origin.x,bounds.y-origin.y,bounds.width,bounds.height];
   };
   return {title:box(view.querySelector('h2')),help:box(view.querySelector('p')),
    scroll:[...box(scroll).slice(0,2),scroll.clientWidth,scroll.clientHeight],
    nodes:Array.from(view.querySelectorAll('.relation-node'),box),x:scroll.scrollLeft,
    extent:[scroll.scrollWidth,scroll.scrollHeight],active:view.querySelector('.selected')?.id,
    canvasFocused:view.querySelector('#relation-canvas')===document.activeElement};
  });
  const relations=page.locator('#relations-view');
  await relations.evaluate(view=>{view.style.width='620px';view.style.height='727px';});
  const wide=await graphLayout();
  for(const [key,expected] of Object.entries({title:[20,16,580,22.61],help:[20,42.61,580,15.96]})){
   assert.ok(wide[key].every((item,i)=>close(item,expected[i])),JSON.stringify(wide));
  }
  for(const [i,expected] of [[0,[92,82.57,260,54]],[1,[134,160.57,260,54]],
   [2,[176,238.57,260,54]],[3,[134,316.57,260,54]]]){
   assert.ok(wide.nodes[i].every((item,j)=>close(item,expected[j])),JSON.stringify(wide));
  }
  const long=graph.getByRole('button',{name:relationFixture[1].title});
  assert.equal(await long.getAttribute('title'),relationFixture[1].title);
  assert.equal(await long.evaluate(node=>getComputedStyle(node).cursor),'pointer');
  assert.ok(await long.evaluate(node=>node.firstElementChild.scrollWidth>node.firstElementChild.clientWidth));
  assert.equal(await graph.locator('svg').first().evaluate(n=>getComputedStyle(n).pointerEvents),'none');
  assert.equal(wide.canvasFocused,false);
  assert.deepEqual(await long.evaluate(n=>{
   const b=n.getBoundingClientRect();
   return [[1,1],[259,1],[1,53],[259,53],[-1,1]].map(([x,y])=>n.contains(document.elementFromPoint(b.x+x,b.y+y)));
  }),[true,true,true,true,false]);
  await relations.evaluate(view=>{view.style.width='330px';});
  const wheelOffsets=await relations.evaluate(view=>{
   const scroll=view.querySelector('.relation-scroll');view.style.height='210px';
   const offsets=[1,1,-1,1].map((deltaY,i)=>{
    scroll.dispatchEvent(new WheelEvent('wheel',{deltaMode:1,deltaY,shiftKey:i===3,cancelable:true}));
    return [scroll.scrollLeft,scroll.scrollTop];
   });
   scroll.scrollTop=0;view.style.height='727px';return offsets;
  });
  assert.deepEqual(wheelOffsets,[[0,48],[0,96],[0,48],[0,96]]);
  const narrowGraph=await graphLayout();
  assert.equal(narrowGraph.extent[0]-narrowGraph.scroll[2],138,JSON.stringify(narrowGraph));
  assert.equal(wide.scroll[3]-narrowGraph.scroll[3],12,JSON.stringify({wide,narrowGraph}));
  await long.click({position:{x:20,y:20}});
  assert.equal((await graphLayout()).x,0);
  await page.locator('.relation-scroll').click({position:{x:22,y:86}});
  await page.keyboard.press('Escape');
  assert(await page.locator('.relation-scroll').evaluate(n=>document.activeElement===n));
  await page.keyboard.press('ArrowRight');
  assert.equal((await graphLayout()).x,16);
  await page.keyboard.press('ArrowLeft');
  assert.equal((await graphLayout()).x,0);
  assert.equal((await graphLayout()).active,'relation-node-1');
  await long.click({position:{x:20,y:20}});
  await page.keyboard.press('Shift+Tab');
  assert(await page.locator('#workspace-tabs [aria-selected=true]').evaluate(n=>n===document.activeElement));
  await long.click({position:{x:20,y:20}});
  await page.keyboard.press('ArrowRight');
  assert.equal((await graphLayout()).x,16);
  await page.keyboard.press('ArrowLeft');
  assert.equal((await graphLayout()).x,0);
  await relations.evaluate(view=>{
   view.dataset.workspacePane='right';
   const divider=document.createElement('div');divider.id='test-divider';
   divider.tabIndex=-1;divider.setAttribute('role','separator');divider.style.position='absolute';view.before(divider);
  });
  await page.keyboard.press('ArrowLeft');
  assert.equal(await focus(),'test-divider');
  await relations.evaluate(view=>{delete view.dataset.workspacePane;document.querySelector('#test-divider').remove();});
  await long.click({position:{x:20,y:20}});
  const offsets=[];
  for(const key of ['ArrowUp','ArrowDown','ArrowDown']){await page.keyboard.press(key);offsets.push((await graphLayout()).x);}
  assert.deepEqual(offsets,[22,64,106]);
  await page.keyboard.press('Enter');
  assert.equal(await active(),'grandchild');assert.equal(await focus(),'MAIN');
  assert.equal(await page.locator('#composer').inputValue(),relationFixture[2].draft);
  const relationTab=page.getByRole('tab',{name:'会话关系'});
  await relationTab.locator('.tab-label').click();
  const returned=await graphLayout();
  assert.equal(returned.active,'relation-node-2');assert.equal(returned.x,106);
  assert.equal(returned.canvasFocused,false);
  assert.equal(await relationTab.evaluate(tab=>tab===document.activeElement),true);
  await page.evaluate(()=>{state.conversations.find(n=>n.id==='root').title='新标题';});
  assert.equal((await graphLayout()).x,106);
  await page.evaluate(()=>openConversation('root'));
  await map.click();
  assert.equal((await graphLayout()).x,0);
  assert.equal((await graphLayout()).active,'relation-node-0');
  assert.equal(await graph.locator('.current').getAttribute('title'),'新标题');
  console.log(JSON.stringify({before,search:open,states:['isolated','root','middle','leaf'],cyclic:cyclic.rows.length,
   graph:{wide,narrow:narrowGraph,offsets,returned}}));
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
