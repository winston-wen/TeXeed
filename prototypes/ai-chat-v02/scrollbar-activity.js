/* Only active scrolling holds a short-lived timer; idle scrollbars stay visible. */
(() => {
  const timers = new WeakMap();
  document.addEventListener('scroll', event => {
    const element = event.target === document ? document.documentElement : event.target;
    if (!(element instanceof Element)) return;
    element.classList.add('scroll-active');
    clearTimeout(timers.get(element));
    timers.set(element, setTimeout(() => {
      timers.delete(element);
      if(!element.hasAttribute('data-scroll-captured'))element.classList.remove('scroll-active');
    }, 500));
  }, { capture: true, passive: true });
  document.addEventListener('texeed-scroll-capture-ended',event=>{
    if(!timers.has(event.target))event.target.classList.remove('scroll-active');
  },true);
})();

// Keep wheel/keyboard scrolling native. Own only pointer capture on a visible
// reading thumb so its cursor and two-point motion threshold are deterministic.
(() => {
  const root=document.documentElement,horizontal='.table-wrap,.equation > .math';
  const rails='#reader,#reader .table-wrap,#reader .equation > .math,#equation-preview .equation-preview-body,.reading-vertical-rail';
  const reader=document.getElementById('reader'),verticalRail=reader?.nextElementSibling?.matches('.reading-vertical-rail')?reader.nextElementSibling:null;
  let active=null;
  const inner=new WeakMap();
  function reflectVertical(){
    const track=reader.clientHeight,extent=reader.scrollHeight,limit=Math.max(0,extent-track);
    verticalRail.style.top=reader.offsetTop+'px';verticalRail.style.height=track+'px';
    const thumb=verticalRail.firstElementChild;
    if(limit>0&&track){
      const length=Math.min(track,Math.max(24,track*track/extent));
      thumb.style.height=length+'px';
      thumb.style.transform='translateY('+Math.max(0,reader.scrollTop)*(track-length)/limit+'px)';
    }
    verticalRail.setAttribute('aria-disabled',String(limit===0));
    verticalRail.setAttribute('aria-valuemax',String(limit));
    verticalRail.setAttribute('aria-valuenow',String(Math.round(reader.scrollTop)));
  }
  if(verticalRail){
    // Keep Chrome's scroll gutter for sizing, but do not let its platform
    // scrollbar repeat a page in parallel with the reader's own page step.
    reader.dataset.customVertical='';
    const measure=new ResizeObserver(reflectVertical);
    measure.observe(reader);
    const thread=document.getElementById('thread');
    if(thread)measure.observe(thread);
    reader.addEventListener('scroll',reflectVertical,{passive:true});
    reflectVertical();
  }
  document.addEventListener('wheel',event=>{
    const target=event.target;
    if(target.closest?.('#equation-preview')) { event.preventDefault(); return; }
    if(verticalRail?.contains(target)) {
      const step=event.deltaMode===WheelEvent.DOM_DELTA_LINE?48:event.deltaMode===WheelEvent.DOM_DELTA_PAGE?reader.clientHeight:1;
      if(!event.shiftKey&&event.deltaY){window.cancelReadingRestore?.();reader.scrollTop+=step*event.deltaY;}
      event.preventDefault();return;
    }
    const node=target.closest?.(horizontal);
    const dx=event.shiftKey&&!event.deltaX?event.deltaY:event.deltaX;
    if(node&&inner.has(node)&&event.deltaMode===WheelEvent.DOM_DELTA_LINE&&dx&&Math.abs(dx)>=(event.shiftKey?0:Math.abs(event.deltaY))){
      node.scrollLeft+=dx*48;
      event.preventDefault();
    }
  },{capture:true,passive:false});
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
    if(outer&&verticalRail&&!verticalRail.contains(event.target))return null;
    if(node.matches(horizontal)){
      const rail=inner.get(node);
      if(!rail||!rail.contains(event.target))return null;
      const track=rail.clientWidth,size=node.scrollWidth,limit=size-track;
      if(limit<=0)return null;
      const length=Math.min(track,Math.max(24,track*track/size)),travel=track-length,value=node.scrollLeft;
      const along=event.clientX-rail.getBoundingClientRect().left,start=Math.max(0,value)*travel/limit;
      return {outer,vertical:false,value,limit,travel,page:along<start?-1:along>=start+length?1:0};
    }
    const rect=node.getBoundingClientRect(),style=getComputedStyle(node);
    const left=node.clientLeft,top=node.clientTop;
    const x=event.clientX-rect.left-left,y=event.clientY-rect.top-top;
    const vg=node.offsetWidth-left-parseFloat(style.borderRightWidth)-node.clientWidth;
    const hg=node.offsetHeight-top-parseFloat(style.borderBottomWidth)-node.clientHeight;
    const vertical=x>=node.clientWidth&&x<node.clientWidth+vg&&y>=0&&y<node.clientHeight;
    const acrossX=!vertical&&!outer&&y>=node.clientHeight&&y<node.clientHeight+hg&&x>=0&&x<node.clientWidth;
    if(!vertical&&!acrossX)return null;
    const track=vertical?node.clientHeight:node.clientWidth;
    const size=vertical?node.scrollHeight:node.scrollWidth;
    if(size<=track)return null;
    const along=vertical?y:x;
    const length=Math.min(track,Math.max(24,track*track/size)),limit=size-track,travel=track-length;
    if(travel<=0)return null;
    const value=vertical?node.scrollTop:node.scrollLeft,start=Math.max(0,value)*travel/limit;
    return {outer,vertical,value,limit,travel,page:along<start?-1:along>=start+length?1:0};
  }
  function reset() {
    if(!active)return;
    const old=active;active=null;
    clearTimeout(old.timer);
    delete root.dataset.readingThumb;
    delete old.node.dataset.scrollCaptured;
    old.node.dispatchEvent(new Event('texeed-scroll-capture-ended'));
    if(old.node.hasPointerCapture(old.id))old.node.releasePointerCapture(old.id);
  }
  document.addEventListener('pointerdown',event=>{
    if(event.button!==0||event.pointerType!=='mouse'||!(event.target instanceof Element))return;
    const control=event.target.closest(rails),node=control===verticalRail?reader:control,hit=node&&thumb(node,event);
    if(!hit)return;
    reset();
    const marking=!hit.outer&&!!node.closest('#thread.answer-marking .answer');
    active={node,id:event.pointerId,x:event.clientX,y:event.clientY,marking,moved:false,...hit,target:event.target};
    node.setPointerCapture(event.pointerId);
    node.dataset.scrollCaptured='';
    root.dataset.readingThumb=marking?'pen':'arrow';
    const gesture=active;
    if(hit.page){
      function movePage(){
        if(gesture.vertical)node.scrollTop+=gesture.page*node.clientHeight;
        else node.scrollLeft+=gesture.page*node.clientWidth;
      }
      function repeat(){
        if(active!==gesture)return;
        if(thumb(node,{clientX:gesture.x,clientY:gesture.y,target:gesture.target})?.page===gesture.page)movePage();
        gesture.timer=setTimeout(repeat,46);
      }
      movePage();
      gesture.timer=setTimeout(repeat,500);
    }else if(!marking)gesture.timer=setTimeout(()=>{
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
    if(gesture.page){
      gesture.x=event.clientX;gesture.y=event.clientY;
      event.preventDefault();event.stopImmediatePropagation();return;
    }
    const dx=event.clientX-gesture.x,dy=event.clientY-gesture.y;
    if(!gesture.moved&&Math.max(Math.abs(dx),Math.abs(dy))>=2){
      gesture.moved=true;clearTimeout(gesture.timer);
      if(!gesture.marking)root.dataset.readingThumb='grabbing';
    }
    const delta=gesture.vertical?dy:dx;
    gesture.node[gesture.vertical?'scrollTop':'scrollLeft']=Math.max(0,Math.min(gesture.limit,gesture.value+delta*gesture.limit/gesture.travel));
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
