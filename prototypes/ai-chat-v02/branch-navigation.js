'use strict';
window.TeXeedBranchNavigation = (() => {
 const prefix='relations:';
 const relationId=tab=>tab?.startsWith(prefix)?tab.slice(prefix.length):null;
 const relationTab=id=>prefix+id;
 const parentOf=c=>c?.branchSource?.parentId??null;
 const svgNS='http://www.w3.org/2000/svg';

 function layout(conversations, current){
  const nodes=new Map(conversations.map(c=>[c.id,c]));
  if(!nodes.has(current))return {rows:[],paths:[],width:360,height:100};
  const edges=conversations.flatMap(c=>nodes.has(parentOf(c))?[[parentOf(c),c.id]]:[]);
  const neighbors=new Map([...nodes.keys()].map(id=>[id,[]]));
  for(const [a,b] of edges){neighbors.get(a).push(b);neighbors.get(b).push(a);}
  function depths(start){
   const found=new Map([[start,0]]),queue=[start];
   for(let i=0;i<queue.length;i++)for(const next of neighbors.get(queue[i])){
    if(found.has(next))continue;found.set(next,found.get(queue[i])+1);queue.push(next);
   }
   return found;
  }
  const component=depths(current), related=edges.filter(([a,b])=>component.has(a)&&component.has(b));
  const received=new Set(related.map(([,b])=>b));
  const root=conversations.find(c=>component.has(c.id)&&!received.has(c.id))?.id??current;
  const order=[],seen=new Set(),pending=[root],distance=depths(root);
  while(pending.length){
   const id=pending.pop();
   if(seen.has(id))continue;
   seen.add(id);order.push(id);
   for(const item of [...neighbors.get(id)].reverse())if(!seen.has(item))pending.push(item);
  }
  const counts=new Map(), routes=related.map(([a,b])=>{
   const pair=JSON.stringify([a,b].sort()),lane=counts.get(pair)??0;
   counts.set(pair,lane+1);return {a,b,lane};
  });
  const left=92+Math.max(0,routes.reduce((max,r)=>Math.max(max,r.lane*8),0)-60);
  const rows=order.map((id,i)=>({id,title:nodes.get(id).title,x:left+Math.min(distance.get(id),6)*42,y:24+i*78}));
  const byId=new Map(rows.map(row=>[row.id,row]));
  const spans=[];
  const paths=routes.map(({a,b,lane})=>{
   const from=byId.get(a),to=byId.get(b),x=Math.min(from.x,to.x)-18-lane*8;
   const offset=Math.max(-19,Math.min(19,!lane?0:(lane%2?1:-1)*Math.ceil(lane/2)*7));
   const y0=from.y+(a===b?13.5:27+offset),y1=to.y+(a===b?40.5:27+offset);
   spans.push({x,top:Math.min(y0,y1),bottom:Math.max(y0,y1)});
   return `M${from.x},${y0}H${x} M${x},${y1}H${to.x} M${to.x-5},${y1-3}L${to.x},${y1}L${to.x-5},${y1+3}`;
  });
  const verticals=[];
  for(const span of spans.sort((a,b)=>a.x-b.x||a.top-b.top)){
   const last=verticals.at(-1);
   if(last&&last.x===span.x&&last.bottom>=span.top)last.bottom=Math.max(last.bottom,span.bottom);
   else verticals.push(span);
  }
  verticals.forEach((v,i)=>paths[i]+=` M${v.x},${v.top}V${v.bottom}`);
  return {rows,paths,width:Math.max(...rows.map(row=>row.x))+292,height:rows.at(-1).y+78};
 }

 function mount({conversations,current,open,returnToSource,openGraph}){
  const byId=id=>document.getElementById(id);
  const map=byId('branch-relations'),parent=byId('branch-upstream'),children=byId('branch-downstream');
  const menu=byId('branch-children'),canvas=byId('relation-canvas');
  for(const button of [map,parent,children,byId('bookmark-ball'),byId('search-prev'),byId('search-next')]){
   const focus=document.createElementNS(svgNS,'svg'),rect=document.createElementNS(svgNS,'rect');
   focus.classList.add('nav-focus');focus.setAttribute('aria-hidden','true');
   rect.setAttribute('width','100%');rect.setAttribute('height','100%');focus.append(rect);button.append(focus);
  }
  const graphScroll=canvas.parentElement,graphStates=new Map();
  graphScroll.addEventListener('wheel',event=>{
   if(event.deltaMode!==WheelEvent.DOM_DELTA_LINE||event.ctrlKey||event.metaKey)return;
   const steps=event.deltaY||(event.shiftKey?event.deltaX:0);
   event.preventDefault();
   graphScroll.scrollTop+=Math.sign(steps)*Math.ceil(Math.abs(steps))*48;
  },{passive:false});
  graphScroll.addEventListener('mousedown',event=>{
   if(event.button===0&&!event.target.closest('.relation-node')){
    event.preventDefault();
    graphScroll.focus({preventScroll:true});
   }
  });
  graphScroll.addEventListener('keydown',event=>{
   if(event.target===graphScroll&&!event.metaKey&&!event.ctrlKey&&!event.altKey&&!event.shiftKey){
    const step={ArrowLeft:[-16,0],ArrowRight:[16,0],ArrowUp:[0,-16],ArrowDown:[0,16]}[event.key];
    if(step){event.preventDefault();graphScroll.scrollBy(...step);return;}
   }
   if(event.key==='Tab'&&event.shiftKey&&!event.metaKey&&!event.ctrlKey&&!event.altKey){
    event.preventDefault();
    document.querySelector('#workspace-tabs [aria-selected="true"]')?.focus({preventScroll:true});
   }
   if(event.key==='Escape'){event.preventDefault();event.stopPropagation();}
  });
  let currentGraph;
  function rememberGraph(){
   if(currentGraph && !graphScroll.closest('.relations-view').hidden){
    currentGraph.x=graphScroll.scrollLeft;
    currentGraph.y=graphScroll.scrollTop;
   }
  }
  const focusWorkspace=()=>document.querySelector('.app').focus({preventScroll:true});
  function openFromNavigation(id){open(id);focusWorkspace();}
  const list=()=>conversations().filter(c=>parentOf(c)===current().id);
  function close(keepFocus=false){
   if(menu.hidden)return;
   menu.hidden=true;children.setAttribute('aria-expanded','false');
   if(keepFocus&&!children.disabled)children.focus({preventScroll:true});
  }
  function refresh(){
   close();
   parent.disabled=parentOf(current())==null;
   children.disabled=list().length===0;
  }
  byId('branch-toolbar').addEventListener('keydown',event=>{
   if(event.repeat&&(event.key==='Enter'||event.key===' '))event.preventDefault();
  });
  map.onclick=()=>{openGraph(relationTab(current().id));focusWorkspace();};
  parent.onclick=()=>{returnToSource();focusWorkspace();};
  children.onclick=()=>{
   if(!menu.hidden){close(true);return;}
   menu.replaceChildren(...list().map(c=>{
    const item=document.createElement('button');
    item.type='button';item.setAttribute('role','menuitem');item.tabIndex=-1;
    item.textContent=c.title;item.title=c.title;
    item.onclick=()=>{close();openFromNavigation(c.id);};return item;
   }));
   const anchor=children.getBoundingClientRect();
   menu.style.left=anchor.left+'px';menu.style.top=anchor.bottom+'px';menu.hidden=false;
   menu.scrollTop=0;
   menu.style.top=Math.max(0,Math.min(anchor.bottom,innerHeight-menu.offsetHeight))+'px';
   menu.style.left=Math.max(0,Math.min(anchor.left,innerWidth-menu.getBoundingClientRect().width))+'px';
   children.setAttribute('aria-expanded','true');children.focus({preventScroll:true});
  };
  children.onkeydown=e=>{
   if(menu.hidden)return;
   if(e.key==='Escape'){e.preventDefault();e.stopPropagation();}
   else if(e.key==='Tab'&&!e.ctrlKey&&!e.metaKey&&!e.altKey){
    e.preventDefault();(e.shiftKey?menu.lastElementChild:menu.firstElementChild)?.focus({preventScroll:true});
   }else if(e.key==='ArrowDown'||e.key==='ArrowUp'){
    e.preventDefault();const row=e.key==='ArrowDown'?menu.firstElementChild:menu.lastElementChild;
    row?.focus({preventScroll:true});row?.scrollIntoView({block:'nearest'});
   }
  };
  menu.onmousemove=e=>{
   const row=e.target.closest('[role=menuitem]');
   if(row&&document.activeElement!==row)row.focus({preventScroll:true});
  };
  menu.onkeydown=e=>{
   const rows=[...menu.children],i=rows.indexOf(document.activeElement);
   if(e.key==='Escape'){e.preventDefault();e.stopPropagation();close(true);return;}
   if(e.ctrlKey||e.metaKey||e.altKey)return;
   if(['Home','End',' '].includes(e.key)){e.preventDefault();return;}
   if(!['ArrowUp','ArrowDown','Tab'].includes(e.key))return;
   e.preventDefault();
   const reverse=e.key==='ArrowUp'||(e.key==='Tab'&&e.shiftKey);
   rows[(i+(reverse?-1:1)+rows.length)%rows.length]?.focus();
  };
  document.addEventListener('pointerdown',e=>{if(!menu.contains(e.target)&&!children.contains(e.target))close();},true);
  window.addEventListener('resize',()=>close());

  function renderGraph(id){
   const {rows,paths,width,height}=layout(conversations(),id);
   const snapshot=JSON.stringify([rows,paths]);
   if(graphStates.get(id)?.snapshot!==snapshot)graphStates.set(id,{selected:id,x:0,y:0,snapshot});
   const viewState=graphStates.get(id);
   currentGraph=viewState;
   const artwork=document.createElementNS(svgNS,'svg');
   artwork.setAttribute('width',width);artwork.setAttribute('height',height);artwork.setAttribute('aria-hidden','true');
   for(const path of paths){
    const edge=document.createElementNS(svgNS,'path');edge.setAttribute('d',path);artwork.append(edge);
   }
   const nodes=rows.map((row,i)=>{
    const node=document.createElement('button');
    node.type='button';node.tabIndex=-1;node.className='relation-node';
    node.style.left=row.x+'px';node.style.top=row.y+'px';
    const label=document.createElement('span');label.className='relation-label';
    label.textContent=row.title+(row.id===id?'（当前）':'');node.append(label);
    node.title=row.title;node.classList.toggle('current',row.id===id);
    node.onclick=()=>{select(i);canvas.focus({preventScroll:true});};
    node.ondblclick=()=>openFromNavigation(row.id);
    node.id='relation-node-'+i;return node;
   });
   canvas.style.width=width+'px';canvas.style.height=height+'px';
   canvas.replaceChildren(artwork,...nodes);
   graphScroll.scrollTo(viewState.x,viewState.y);
   let selected=0;
   function select(i,reveal=false){
    if(!nodes.length)return;
    nodes[selected].classList.remove('selected');
    selected=Math.min(nodes.length-1,Math.max(0,i));
    nodes[selected].classList.add('selected');
    viewState.selected=rows[selected].id;
    if(reveal){
     const node=nodes[selected].getBoundingClientRect(),clip=graphScroll.getBoundingClientRect();
     const x=node.left<clip.left?node.left-clip.left:Math.max(0,node.right-clip.left-graphScroll.clientWidth);
     const y=node.top<clip.top?node.top-clip.top:Math.max(0,node.bottom-clip.top-graphScroll.clientHeight);
     graphScroll.scrollBy(x,y);
    }
   }
   const active=rows.findIndex(row=>row.id===viewState.selected);
   select(active<0?rows.findIndex(row=>row.id===id):active);
   canvas.onkeydown=e=>{
    if(['ArrowLeft','ArrowRight'].includes(e.key)&&!e.altKey&&!e.ctrlKey&&!e.metaKey&&!e.shiftKey){
     e.preventDefault();
     const divider=graphScroll.closest('[data-workspace-pane]')?.previousElementSibling;
     if(e.key==='ArrowLeft'&&graphScroll.scrollTop===0&&divider?.matches('[role=separator]')){
      divider.focus({preventScroll:true});return;
     }
     graphScroll.scrollLeft+=e.key==='ArrowRight'?16:-16;
    }else if(['ArrowUp','ArrowDown'].includes(e.key)){
     e.preventDefault();select(selected+(e.key==='ArrowUp'?-1:1),true);
    }else if(e.key==='Enter'&&rows[selected]){e.preventDefault();openFromNavigation(rows[selected].id);}
   };
  }
  return {refresh,close,renderGraph,rememberGraph,closeGraph:id=>graphStates.delete(id)};
 }
 return {relationId,relationTab,mount,layout};
})();
