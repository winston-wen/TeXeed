'use strict';

function installReaderDragScroll(reader) {
 let point=null, horizontal=null, cleanupTimer=0;
 const root=document.documentElement;
 const swallow=event=>{event.preventDefault();event.stopImmediatePropagation();};
 const blockedEvents=['click','auxclick','contextmenu','dragstart','selectstart'];

 function release() {
  point=null;horizontal=null;
  root.classList.remove('reader-grabbing');
 }
 function cleanup() {
  clearTimeout(cleanupTimer);cleanupTimer=0;
  release();
  for(const type of blockedEvents)window.removeEventListener(type,swallow,true);
  window.removeEventListener('mousemove',move,true);
  window.removeEventListener('mouseup',up,true);
  window.removeEventListener('blur',cleanup);
 }
 function move(event) {
  if(!point)return;
  if((event.buttons&3)!==3){release();if(!(event.buttons&3))cleanup();return;}
  if(horizontal?.isConnected)horizontal.scrollLeft+=point.x-event.clientX;
  reader.scrollTop+=point.y-event.clientY;
  point={x:event.clientX,y:event.clientY};
  swallow(event);
 }
 function up(event) {
  if(event.button!==0&&event.button!==2)return;
  release();swallow(event);
  // Browsers can dispatch a click or a context menu after mouseup.
  if(!(event.buttons&3))cleanupTimer=setTimeout(cleanup,0);
 }

 reader.addEventListener('mousedown',event=>{
  if(event.button===0 && event.buttons===1 && event.detail===1 &&
     !event.shiftKey && !event.ctrlKey && !event.altKey && !event.metaKey &&
     event.target.closest('th,td') && !event.target.closest('a,button,input,textarea,select,[contenteditable=true]')){
   const selection=window.getSelection();
   if(selection?.rangeCount && !selection.isCollapsed){
    const hit=document.caretPositionFromPoint?.(event.clientX,event.clientY);
    const range=selection.getRangeAt(0);
    if(hit && range.isPointInRange(hit.offsetNode,hit.offset)) selection.collapse(hit.offsetNode,hit.offset);
   }
  }
  if((event.button!==0&&event.button!==2)||(event.buttons&3)!==3)return;
  cleanup();
  for(let node=event.target;node&&node!==reader;node=node.parentElement){
   if(node.scrollWidth>node.clientWidth&&/^(auto|scroll)$/.test(getComputedStyle(node).overflowX)){
    horizontal=node;break;
   }
  }
  if(!horizontal&&reader.scrollHeight<=reader.clientHeight)return;
  point={x:event.clientX,y:event.clientY};
  root.classList.add('reader-grabbing');
  for(const type of blockedEvents)window.addEventListener(type,swallow,true);
  window.addEventListener('mousemove',move,true);
  window.addEventListener('mouseup',up,true);
  window.addEventListener('blur',cleanup);
  swallow(event);
 },true);
}
