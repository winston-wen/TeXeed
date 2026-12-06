/* Only active scrolling holds a short-lived timer; idle scrollbars stay visible. */
(() => {
  const timers = new WeakMap();
  document.addEventListener('scroll', event => {
    const element = event.target === document ? document.documentElement : event.target;
    if (!(element instanceof Element)) return;
    element.classList.add('scroll-active');
    clearTimeout(timers.get(element));
    timers.set(element, setTimeout(() => { element.classList.remove('scroll-active'); timers.delete(element); },
      element.id === 'composer' ? 500 : 550));
  }, { capture: true, passive: true });
})();

// Keep wheel/keyboard scrolling native. Own only pointer capture on a visible
// reading thumb so its cursor and two-point motion threshold are deterministic.
(() => {
  const root=document.documentElement,horizontal='.table-wrap,.equation > .math',rails='#reader,#reader .table-wrap,#reader .equation > .math';
  let active=null;
  const inner=new WeakMap();
  function updateRail(node) {
    const track=node.clientWidth,size=node.scrollWidth,limit=size-track;
    let rail=inner.get(node);
    if(limit<1||!track){
      if(rail){
        window.dispatchEvent(new Event('texeed-reading-layout'));
        rail.remove();inner.delete(node);node.classList.remove('has-reading-horizontal-rail');
      }
      return;
    }
    if(!rail){
      window.dispatchEvent(new Event('texeed-reading-layout'));
      rail=document.createElement('span');
      rail.className='reading-horizontal-rail';
      rail.setAttribute('role','scrollbar');rail.setAttribute('aria-orientation','horizontal');
      rail.setAttribute('aria-label','横向滚动条');rail.setAttribute('aria-valuemin','0');
      rail.append(document.createElement('i'));
      inner.set(node,rail);node.append(rail);node.classList.add('has-reading-horizontal-rail');
    }
    const length=Math.min(track,Math.max(24,track*track/size));
    rail.firstElementChild.style.width=length+'px';
    rail.firstElementChild.style.transform='translateX('+(Math.max(0,node.scrollLeft)*(track-length)/limit)+'px)';
    rail.setAttribute('aria-valuemax',String(limit));rail.setAttribute('aria-valuenow',String(Math.round(node.scrollLeft)));
  }
  const resize=new ResizeObserver(entries=>{for(const {target} of entries)updateRail(target);});
  function collect(node,list) {
    if(!(node instanceof Element))return;
    if(node.matches(horizontal))list.add(node);
    node.querySelectorAll(horizontal).forEach(el=>list.add(el));
  }
  const thread=document.getElementById('thread');
  if(thread){
    const initial=new Set();collect(thread,initial);
    initial.forEach(node=>{resize.observe(node);updateRail(node);});
    new MutationObserver(records=>{
      const refresh=new Set(),removed=new Set();
      for(const record of records){
        const owner=record.target.closest?.(horizontal);
        if(owner)refresh.add(owner);
        record.addedNodes.forEach(node=>collect(node,refresh));
        record.removedNodes.forEach(node=>collect(node,removed));
      }
      removed.forEach(node=>{if(!node.isConnected)resize.unobserve(node);});
      refresh.forEach(node=>{if(node.isConnected){resize.observe(node);updateRail(node);}});
    }).observe(thread,{childList:true,subtree:true});
  }
  document.addEventListener('scroll',event=>{if(inner.has(event.target))updateRail(event.target);},true);
  function thumb(node,event) {
    const outer=node.id==='reader';
    if(!outer){
      const rail=inner.get(node);
      if(!rail||!rail.contains(event.target))return null;
      const track=rail.clientWidth,size=node.scrollWidth,limit=size-track;
      if(limit<=0)return null;
      const length=Math.min(track,Math.max(24,track*track/size)),travel=track-length,value=node.scrollLeft;
      const along=event.clientX-rail.getBoundingClientRect().left,start=Math.max(0,value)*travel/limit;
      return {outer,value,limit,travel,page:along<start?-1:along>=start+length?1:0};
    }
    const rect=node.getBoundingClientRect(),style=getComputedStyle(node);
    const left=node.clientLeft,top=node.clientTop;
    const gutter=outer?node.offsetWidth-left-parseFloat(style.borderRightWidth)-node.clientWidth
      :node.offsetHeight-top-parseFloat(style.borderBottomWidth)-node.clientHeight;
    if(gutter<1)return null;
    const track=outer?node.clientHeight:node.clientWidth;
    const size=outer?node.scrollHeight:node.scrollWidth;
    if(size<=track)return null;
    const cross=outer?event.clientX-rect.left-left-node.clientWidth:event.clientY-rect.top-top-node.clientHeight;
    const along=outer?event.clientY-rect.top-top:event.clientX-rect.left-left;
    if(cross<0||cross>=gutter||along<0||along>=track)return null;
    const length=Math.min(track,Math.max(24,track*track/size)),limit=size-track,travel=track-length;
    const value=outer?node.scrollTop:node.scrollLeft,start=Math.max(0,value)*travel/limit;
    return along>=start&&along<start+length&&travel>0?{outer,value,limit,travel,page:0}:null;
  }
  function reset() {
    if(!active)return;
    const old=active;active=null;
    clearTimeout(old.timer);
    delete root.dataset.readingThumb;
    if(old.node.hasPointerCapture(old.id))old.node.releasePointerCapture(old.id);
  }
  document.addEventListener('pointerdown',event=>{
    if(event.button!==0||event.pointerType!=='mouse'||!(event.target instanceof Element))return;
    const node=event.target.closest(rails),hit=node&&thumb(node,event);
    if(!hit)return;
    if(hit.page){
      node.scrollLeft+=hit.page*node.clientWidth;
      event.preventDefault();
      event.stopImmediatePropagation();
      return;
    }
    reset();
    const marking=!hit.outer&&!!node.closest('#thread.answer-marking .answer');
    active={node,id:event.pointerId,x:event.clientX,y:event.clientY,marking,moved:false,...hit};
    node.setPointerCapture(event.pointerId);
    root.dataset.readingThumb=marking?'pen':'arrow';
    const gesture=active;
    if(!marking)gesture.timer=setTimeout(()=>{
      if(active===gesture&&!gesture.moved)root.dataset.readingThumb='grab';
    },400);
    window.cancelReadingRestore?.();
    if(hit.outer)window.dispatchEvent(new Event('texeed-reading-thumb-press'));
    event.preventDefault();
    event.stopImmediatePropagation();
  },true);
  document.addEventListener('pointermove',event=>{
    const gesture=active;
    if(!gesture||gesture.id!==event.pointerId)return;
    if(!(event.buttons&1)){reset();return;}
    const dx=event.clientX-gesture.x,dy=event.clientY-gesture.y;
    if(!gesture.moved&&Math.max(Math.abs(dx),Math.abs(dy))>=2){
      gesture.moved=true;clearTimeout(gesture.timer);
      if(!gesture.marking)root.dataset.readingThumb='grabbing';
    }
    const delta=gesture.outer?dy:dx;
    gesture.node[gesture.outer?'scrollTop':'scrollLeft']=Math.max(0,Math.min(gesture.limit,gesture.value+delta*gesture.limit/gesture.travel));
    event.preventDefault();
    event.stopImmediatePropagation();
  },true);
  for(const type of ['pointerup','pointercancel','lostpointercapture']){
    document.addEventListener(type,event=>{
      if(active?.id===event.pointerId)reset();
      else if(type!=='pointerup'||!event.target.closest?.('.reading-horizontal-rail'))return;
      event.preventDefault();
      event.stopImmediatePropagation();
    },true);
  }
  document.addEventListener('click',event=>{
    if(event.target.closest?.('.reading-horizontal-rail')){event.preventDefault();event.stopImmediatePropagation();}
  },true);
  window.addEventListener('blur',reset);
})();
