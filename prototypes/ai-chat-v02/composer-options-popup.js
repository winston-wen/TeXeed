'use strict';

class ComposerOptionsPopup {
  constructor(anchor, menu, closeUnrelated, run) {
    this.anchor=anchor;
    this.menu=menu;
    this.rows=[...menu.querySelectorAll('[data-option]')];
    this.closeUnrelated=closeUnrelated;
    this.run=run;
    this.point=null;
    this.hot=-1;
    this.swallow=null;
    this.rows.forEach((row,i)=>{
      row.setAttribute('role','menuitem');
      row.tabIndex=-1;
      row.addEventListener('pointermove',()=>this.highlight(i));
      row.addEventListener('click',()=>{
        this.close();
        this.run(row.dataset.option);
      });
    });
    anchor.setAttribute('aria-haspopup','menu');
    anchor.setAttribute('aria-controls',menu.id);
    anchor.setAttribute('aria-expanded','false');
    anchor.addEventListener('click',event=>this.toggle(event.detail ? [event.clientX,event.clientY] : this.center()));
    anchor.addEventListener('contextmenu',event=>{
      event.preventDefault();
      this.toggle(event.detail||event.clientX||event.clientY?[event.clientX,event.clientY]:this.center());
    });
    document.addEventListener('pointermove',event=>{ this.point=[event.clientX,event.clientY]; },true);
    document.addEventListener('pointerdown',event=>this.pointerDown(event),true);
    document.addEventListener('click',event=>{
      if(!event.detail||!this.swallow?.contains(event.target))return;
      this.swallow=null;
      event.preventDefault();event.stopImmediatePropagation();
    },true);
    document.addEventListener('keydown',event=>this.key(event),true);
    window.addEventListener('resize',()=>this.position());
    window.addEventListener('blur',()=>this.close(false));
  }

  center() {
    const r=this.anchor.getBoundingClientRect();
    return [r.left+r.width/2,r.top+r.height/2];
  }

  toggle(point) {
    if(!this.menu.hidden){this.close();return;}
    this.closeUnrelated();
    this.origin=point;
    this.menu.hidden=false;
    this.menu.showPopover();
    this.position();
    this.anchor.setAttribute('aria-expanded','true');
    this.menu.focus({preventScroll:true});
  }

  position() {
    if(this.menu.hidden)return;
    const [x,y]=this.origin, rect=this.menu.getBoundingClientRect();
    this.menu.style.left=Math.max(0,Math.min(x,innerWidth-rect.width))+'px';
    this.menu.style.top=Math.max(0,Math.min(y+rect.height<=innerHeight?y:y-rect.height,innerHeight-rect.height))+'px';
  }

  close(restore=true) {
    if(this.menu.hidden)return;
    this.menu.hidePopover();
    this.menu.hidden=true;
    this.rows[this.hot]?.classList.remove('command-hot');
    this.hot=-1;
    this.anchor.setAttribute('aria-expanded','false');
    if(restore)this.anchor.focus({preventScroll:true});
  }

  highlight(index) {
    if(index===this.hot)return;
    this.rows[this.hot]?.classList.remove('command-hot');
    this.hot=index;
    const row=this.rows[index];
    row.classList.add('command-hot');
    row.focus({preventScroll:true});
  }

  pointerDown(event) {
    this.swallow=null;
    if(this.menu.hidden||this.menu.contains(event.target))return;
    const target=this.anchor.contains(event.target)?this.anchor:event.target.closest('#entries-button,#attachments-button');
    this.close(false);
    if(!target)return;
    this.swallow=target;
    target.focus({preventScroll:true});
    event.preventDefault();event.stopImmediatePropagation();
  }

  key(event) {
    let action;
    if(this.menu.hidden){
      if(event.target!==this.anchor)return;
      if(event.key==='ContextMenu'||event.key==='F10'&&event.shiftKey)action=()=>this.toggle(this.center());
      else if(event.key==='Enter'||event.key===' ')action=()=>this.toggle(this.point||this.center());
    }else if(event.key==='Escape')action=()=>this.close();
    else if(event.key==='Enter')action=()=>this.rows[this.hot]?.click();
    else if([' ','ArrowLeft','ArrowRight'].includes(event.key))action=()=>{};
    else if(['Tab','ArrowUp','ArrowDown'].includes(event.key)){
      const step=event.key==='ArrowUp'||event.key==='Tab'&&event.shiftKey?-1:1;
      const current=this.hot<0&&step<0?0:this.hot;
      action=()=>this.highlight((current+step+this.rows.length)%this.rows.length);
    }
    if(!action)return;
    event.preventDefault();event.stopImmediatePropagation();
    if(!event.repeat||['Tab','ArrowUp','ArrowDown'].includes(event.key))action();
  }
}
