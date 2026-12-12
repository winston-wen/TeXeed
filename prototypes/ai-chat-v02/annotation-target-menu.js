'use strict';

const annotationTitleGraphemes=new Intl.Segmenter('zh',{granularity:'grapheme'});
function renderAnnotationTargets(fallback,sessions,select){
 const menu=fallback.parentElement;
 menu.querySelectorAll('[data-annotation-target]').forEach(item=>item.remove());
 fallback.hidden=sessions.length>1;
 if(sessions.length<=1)return;

 const names=sessions.map(session=>Array.from(annotationTitleGraphemes.segment(session.title.trim()||'新对话'),
  item=>item.segment).slice(0,5).join(''));
 const counts=new Map(),seen=new Map();
 for(const name of names)counts.set(name,(counts.get(name)||0)+1);
 const choices=sessions.map((session,index)=>{
  const name=names[index],number=(seen.get(name)||0)+1;seen.set(name,number);
  const suffix=counts.get(name)>1?'（'+number+'）':'';
  const item=button((index<3?'批注到会话“'+name+'”':name)+suffix);
  item.title=session.title;item.onclick=()=>select(session);
  return item;
 });
 fallback.after(...choices.slice(0,3));
 if(choices.length<=3)return;

 const overflow=button('批注到会话 ›'),children=document.createElement('div');
 overflow.setAttribute('aria-expanded','false');
 children.className='annotation-target-children';children.dataset.annotationTarget='';
 children.setAttribute('role','group');children.setAttribute('aria-label','更多会话');
 children.hidden=true;children.append(...choices.slice(3));
 overflow.setAttribute('aria-haspopup','menu');
 children.setAttribute('role','menu');
 function expand(open){
  if(!overflow.isConnected||overflow.disabled)return;
  children.hidden=!open;
  overflow.setAttribute('aria-expanded',String(open));
  if(!open)return;
  const box=overflow.getBoundingClientRect(),width=children.offsetWidth;
  children.style.left=Math.max(0,box.right+width<=innerWidth?box.right-1:box.left-width-1)+'px';
  children.style.top=Math.max(0,Math.min(box.top,innerHeight-children.offsetHeight))+'px';
 }
 overflow.onclick=()=>expand(true);
 overflow.onpointerenter=()=>expand(true);
 for(const row of menu.children)if(row!==fallback)row.onpointerenter=()=>expand(false);
 choices[2].after(overflow,children);

 function button(label){
  const item=document.createElement('button');
  item.type='button';item.tabIndex=-1;item.setAttribute('role','menuitem');item.dataset.annotationTarget='';item.textContent=label;
  return item;
 }
}
