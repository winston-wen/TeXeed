'use strict';

// The reading viewport keeps the activation point fixed while the pointer
// determines scrolling direction and speed. Nothing runs while it is idle.
function installReaderAutoScroll(reader,onFirstMovement) {
 let anchor=null, indicator=null, frame=0, previousTime=0, pointerY=0, remainder=0, middleDown=false, dragged=false, moved=false;
 const deadZone=12, maxSpeed=1800;
 const maximum=()=>Math.max(0,reader.scrollHeight-reader.clientHeight);
 const speed=()=>{
  const distance=pointerY-anchor.y;
  return Math.sign(distance)*Math.min(maxSpeed,Math.max(0,Math.abs(distance)-deadZone)*4);
 };
 const canMove=velocity=>velocity<0&&reader.scrollTop>0||velocity>0&&reader.scrollTop<maximum();
 const tick=time=>{
  frame=0;
  if(!anchor)return;
  const velocity=speed();
  if(!canMove(velocity))return;
  const seconds=Math.min(Math.max((time-previousTime)/1000,0),.1);
  previousTime=time;
  const before=reader.scrollTop,top=Math.max(0,Math.min(maximum(),before+velocity*seconds+remainder));
  reader.scrollTop=top;
  remainder=top-reader.scrollTop;
  if(!moved&&reader.scrollTop!==before){moved=true;onFirstMovement?.();}
  if(anchor&&canMove(velocity))frame=requestAnimationFrame(tick);
 };
 function position(){
  const {left,top}=reader.getBoundingClientRect();
  const clamp=(value,start,length)=>start+(length<49?length/2:Math.max(24.5,Math.min(length-24.5,value-start)));
  indicator.style.left=clamp(anchor.x,left,reader.clientWidth)+'px';
  indicator.style.top=clamp(anchor.y,top,reader.clientHeight)+'px';
 }
 function move(event){
  pointerY=event.clientY;
  if(middleDown&&Math.hypot(event.clientX-anchor.x,event.clientY-anchor.y)>deadZone)dragged=true;
  position();
  if(!canMove(speed())){if(frame)cancelAnimationFrame(frame);frame=0;remainder=0;return;}
  if(!frame){previousTime=performance.now();frame=requestAnimationFrame(tick);}
 }
 function up(event){if(event.button!==1||!middleDown)return;middleDown=false;if(dragged)stop();}
 function down(event){
  event.preventDefault();event.stopPropagation();
  // Dismissing the anchor must not also activate the item beneath the click.
  const type=event.button===0?'click':event.button===1?'auxclick':'contextmenu';
  const swallow=click=>{click.preventDefault();click.stopImmediatePropagation();window.removeEventListener(type,swallow,true);};
  window.addEventListener(type,swallow,true);
  window.addEventListener('mouseup',()=>setTimeout(()=>window.removeEventListener(type,swallow,true),0),{capture:true,once:true});
  stop();
 }
 function wheel(event){
  if(event.shiftKey||!event.deltaY||Math.abs(event.deltaY)<Math.abs(event.deltaX||0))return;
  if(event.deltaY>0?reader.scrollTop>=maximum()-.5:reader.scrollTop<=.5)stop();
 }
 function key(event){if(event.key==='Escape'){event.preventDefault();event.stopPropagation();}stop();}
 function hidden(){if(document.hidden)stop();}
 function stop(){
  if(!anchor)return;
  anchor=null;previousTime=remainder=0;middleDown=dragged=moved=false;
  if(frame)cancelAnimationFrame(frame);frame=0;
  indicator.remove();indicator=null;
  window.removeEventListener('mousemove',move,true);window.removeEventListener('mouseup',up,true);
  window.removeEventListener('mousedown',down,true);window.removeEventListener('keydown',key,true);
  window.removeEventListener('wheel',wheel,true);window.removeEventListener('blur',stop);window.removeEventListener('resize',position);
  document.removeEventListener('visibilitychange',hidden);
 }
 reader.addEventListener('mousedown',event=>{
  if(event.button!==1||event.defaultPrevented||event.altKey||event.ctrlKey||event.metaKey||event.shiftKey||maximum()<=.5||
     event.target.closest('input,textarea,select,button,a,[role="button"]:not(img.zoomable-image),[contenteditable]:not([contenteditable="false"])'))return;
  for(let node=event.target;node&&node!==reader;node=node.parentElement){
   const style=getComputedStyle(node);
   if((/(auto|scroll)/.test(style.overflowX)&&node.scrollWidth>node.clientWidth+.5)||
      (/(auto|scroll)/.test(style.overflowY)&&node.scrollHeight>node.clientHeight+.5))return;
  }
  event.preventDefault();
  anchor={x:event.clientX,y:event.clientY};pointerY=event.clientY;middleDown=true;dragged=moved=false;
  indicator=document.createElement('div');indicator.className='autoscroll-indicator';indicator.setAttribute('aria-hidden','true');
  position();
  indicator.innerHTML='<svg viewBox="0 0 48 48" aria-hidden="true"><path d="M18 17l6-6 6 6M18 31l6 6 6-6"/><circle cx="24" cy="24" r="2.6"/></svg>';
  document.body.append(indicator);
  window.addEventListener('mousemove',move,true);window.addEventListener('mouseup',up,true);
  window.addEventListener('mousedown',down,true);window.addEventListener('keydown',key,true);
  window.addEventListener('wheel',wheel,{capture:true,passive:true});window.addEventListener('blur',stop);window.addEventListener('resize',position);
  document.addEventListener('visibilitychange',hidden);
 });
 return stop;
}
