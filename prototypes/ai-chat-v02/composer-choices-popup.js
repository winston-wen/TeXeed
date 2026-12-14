'use strict';

// The native selects retain their value/change contract. Only their open list and input routing are replaced.
class ComposerChoicesPopup {
  constructor(anchors, closeOtherPopups) {
    this.anchors=new Set(anchors);
    this.closeOtherPopups=closeOtherPopups;
    this.list=document.createElement('div');
    this.list.id='composer-choice-list';
    this.list.className='composer-choices';
    this.list.setAttribute('popover','manual');
    this.list.setAttribute('role','listbox');
    document.body.append(this.list);
    this.anchor=null;
    this.swallowedClick=null;
    for(const anchor of anchors){
      anchor.setAttribute('aria-controls',this.list.id);
      anchor.setAttribute('aria-expanded','false');
      anchor.addEventListener('mousedown',event=>{
        if(event.button===0)event.preventDefault(); // Suppress the platform list.
      });
    }
    document.addEventListener('pointerdown',event=>this.pointerDown(event),true);
    document.addEventListener('click',event=>this.click(event),true);
    document.addEventListener('keydown',event=>this.key(event),true);
    window.addEventListener('resize',()=>this.position());
    window.addEventListener('blur',()=>this.close(false));
    this.list.addEventListener('wheel',event=>{
      if(!event.deltaY||event.ctrlKey||this.list.children.length<=this.pageSize)return;
      const line=event.deltaMode===WheelEvent.DOM_DELTA_LINE;
      if(!line&&(event.deltaMode!==WheelEvent.DOM_DELTA_PIXEL||Math.abs(event.deltaY)!==120))return;
      event.preventDefault();
      this.scrollToRow(this.firstRow()+Math.sign(event.deltaY)*(line?Math.abs(event.deltaY):3));
    },{passive:false});
    this.resize=new ResizeObserver(()=>this.position());
  }

  open(anchor, mouse) {
    if(anchor.disabled || (!anchor.options.length && anchor.id!=='model'))return;
    this.closeOtherPopups();
    this.anchor=anchor;
    this.mouse=mouse;
    this.selected=anchor.selectedIndex;
    this.hot=Math.max(0,this.selected);
    this.focused=this.hot;
    this.list.setAttribute('aria-label',anchor.getAttribute('aria-label')||'');
    this.list.replaceChildren(...Array.from(anchor.options,(item,index)=>{
      const row=document.createElement('div');
      row.className='composer-choice-row';
      row.setAttribute('role','option');
      row.setAttribute('aria-selected',String(this.selected===index));
      row.setAttribute('aria-disabled',String(item.disabled));
      row.tabIndex=-1;
      row.dataset.index=index;
      row.textContent=item.text;
      row.title=item.text;
      row.classList.toggle('choice-hot',this.hot===index);
      row.addEventListener('pointermove',()=>this.highlight(index));
      return row;
    }));
    anchor.setAttribute('aria-expanded','true');
    this.list.showPopover();
    this.position();
    this.scrollToRow(this.focused);
    if(anchor.options.length)this.focus(this.focused,false);
    else anchor.focus({preventScroll:true});
    this.resize.observe(anchor);
  }

  position() {
    if(!this.anchor)return;
    const a=this.anchor.getBoundingClientRect();
    if(!a.width){this.close(false);return;}
    const ideal=Math.min(320,2+this.list.children.length*27.29), below=innerHeight-a.bottom, above=a.top;
    const down=below>=ideal||below>=above, room=down?below:above;
    const height=Math.min(ideal,Math.max(29.29,room));
    this.list.style.height=height+'px';
    this.list.style.minWidth=Math.min(innerWidth,a.width)+'px';
    this.list.style.maxWidth=innerWidth+'px';
    this.step=this.list.firstElementChild?.getBoundingClientRect().height||27.29;
    this.pageSize=Math.max(1,Math.floor((height-2)/this.step));
    // A partial row can be seen below a full page but never counts as a navigation stop.
    const extra=this.list.children.length>this.pageSize?height-2-this.step*this.pageSize:0;
    this.list.style.setProperty('--tail',Math.max(0,extra)+'px');
    const width=this.list.offsetWidth;
    this.list.style.left=Math.max(0,Math.min(a.left,innerWidth-width))+'px';
    this.list.style.top=(down?a.bottom:a.top-height)+'px';
  }

  close(restore=true) {
    const anchor=this.anchor;
    if(!anchor)return;
    this.anchor=null;
    this.resize.disconnect();
    anchor.setAttribute('aria-expanded','false');
    this.list.hidePopover();
    this.list.replaceChildren();
    if(restore)anchor.focus({preventScroll:true});
  }

  highlight(index) {
    if(this.hot===index)return;
    this.list.children[this.hot]?.classList.remove('choice-hot');
    this.hot=index;
    this.list.children[index]?.classList.add('choice-hot');
  }

  firstRow() { return Math.round(this.list.scrollTop/this.step); }

  scrollToRow(index) {
    const last=Math.max(0,this.list.children.length-this.pageSize);
    this.list.scrollTop=Math.max(0,Math.min(index,last))*this.step;
  }

  reveal(index) {
    const first=this.firstRow();
    if(index<first)this.scrollToRow(index);
    else if(index>=first+this.pageSize)this.scrollToRow(index-this.pageSize+1);
  }

  page(direction) {
    const first=this.firstRow();
    const edge=direction>0?Math.min(this.list.children.length-1,first+this.pageSize-1):first;
    this.focus(this.focused===edge?edge+direction*this.pageSize:edge);
  }

  focus(index, updateHighlight=true) {
    const items=this.list.children;
    const i=Math.max(0,Math.min(items.length-1,index)), row=items[i];
    if(!row)return;
    this.focused=i;
    if(updateHighlight)this.highlight(i);
    row.focus({preventScroll:true});
    this.reveal(i);
  }

  choose(anchor,index) {
    const option=anchor.options[index];
    if(!option||option.disabled||index===anchor.selectedIndex)return;
    anchor.selectedIndex=index;
    // Model/effort persistence moves focus back to the document window.
    if(anchor.id!=='permission')anchor.blur();
    anchor.dispatchEvent(new Event('input',{bubbles:true}));
    anchor.dispatchEvent(new Event('change',{bubbles:true}));
  }

  accept(index) {
    const anchor=this.anchor;
    if(!anchor)return;
    this.close();
    this.choose(anchor,index);
  }

  pointerDown(event) {
    const target=event.target, anchor=this.anchor;
    this.swallowedClick=null;
    if(anchor){
      if(this.list.contains(target))return;
      const consume=this.mouse||anchor.contains(target);
      this.close();
      if(consume){
        this.swallowedClick=target;
        event.preventDefault();event.stopImmediatePropagation();
        return;
      }
    }
    if(event.button===0&&this.anchors.has(target)){
      this.open(target,true);
      event.preventDefault();event.stopImmediatePropagation();
    }
  }

  click(event) {
    if(this.swallowedClick?.contains(event.target)){
      this.swallowedClick=null;event.preventDefault();event.stopImmediatePropagation();return;
    }
    const row=event.target.closest('.composer-choice-row');
    if(this.anchor&&row&&this.list.contains(row)){
      this.accept(Number(row.dataset.index));
      event.preventDefault();event.stopImmediatePropagation();
    }
  }

  key(event) {
    if(this.anchor){
      const index=this.focused, length=this.list.children.length;
      if(!length){this.close();if(event.key!=='Tab'){event.preventDefault();event.stopImmediatePropagation();}return;}
      let action;
      if(event.key==='Escape')action=()=>this.close();
      else if(event.key==='Enter'||event.key==='F4'||(event.altKey&&['ArrowDown','ArrowUp'].includes(event.key)))
        action=()=>{if(!event.repeat)this.accept(this.hot);};
      else if(event.key===' ')action=()=>{};
      else if(event.key==='Tab')action=()=>this.focus((index+(event.shiftKey?-1:1)+length)%length,false);
      else if(['ArrowUp','ArrowDown'].includes(event.key))action=()=>{this.reveal(index);this.focus(index+(event.key==='ArrowDown'?1:-1));};
      else if(event.key==='PageDown'||event.key==='PageUp')action=()=>this.page(event.key==='PageDown'?1:-1);
      else if(event.key==='Home'||event.key==='End')action=()=>this.focus(event.key==='Home'?0:length-1);
      if(action){event.preventDefault();event.stopImmediatePropagation();action();}
      return;
    }
    const anchor=event.target;
    if(!this.anchors.has(anchor)||anchor.disabled)return;
    let action;
    const arrow=['ArrowDown','ArrowUp'].includes(event.key);
    if(event.key==='F4'||(arrow&&event.altKey))action=()=>{if(!event.repeat)this.open(anchor,false);};
    else if(arrow&&!event.shiftKey&&!event.metaKey)action=()=>this.choose(anchor,anchor.selectedIndex+(event.key==='ArrowDown'?1:-1));
    else if(event.key===' '||event.key==='Enter')action=()=>{};
    if(action){event.preventDefault();event.stopImmediatePropagation();action();}
  }
}
