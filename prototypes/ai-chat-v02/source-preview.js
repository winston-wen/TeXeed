'use strict';

function openChatSourcePreview(title,lines,targetLine,path) {
  const make=(tag,style='')=>{const el=document.createElement(tag);el.className=style;return el;};
  const owner=document.activeElement;
  const box=make('dialog','revision-approval-window source-preview-window');
  box.tabIndex=-1;box.setAttribute('aria-label',title);box.setAttribute('aria-modal','false');
  const header=make('header');
  const caption=make('h2');caption.textContent=title;
  const actions=make('div','revision-caption-actions');
  const system=make('div','revision-system-menu');system.hidden=true;system.setAttribute('role','menu');
  function action(label,klass,invoke){
    const control=make('button',klass);
    control.type='button';control.setAttribute('aria-label',label);control.title=label;
    control.tabIndex=-1;control.onclick=invoke;return control;
  }
  const close=action('关闭','revision-caption-close',()=>box.close());
  const mini=action('最小化','revision-caption-min',()=>toggleMin());
  const zoom=action('最大化','revision-caption-max',()=>toggleZoom());
  const icon=make('img','revision-caption-icon');icon.src=DATA.captionIcon;icon.alt='';
  const iconAction=action('窗口菜单','revision-caption-menu-button',()=>showMenu());
  iconAction.append(icon);actions.append(mini,zoom,close);header.append(iconAction,caption,actions,system);
  const body=make('div','source-preview-scroll');body.tabIndex=-1;body.setAttribute('aria-label','只读项目源码');
  body.style.setProperty('--source-gutter',(Math.max(2,String(lines.length).length)*7+5)+'px');
  for(const [index,text] of lines.entries()){
    const line=make('div','source-line');
    line.classList.toggle('selected',targetLine===index+1);
    const number=make('span','source-number');number.textContent=index+1;number.setAttribute('aria-hidden','true');
    const code=make('span','source-code');code.textContent=text;
    line.append(number,code);body.append(line);
  }
  box.append(header,body);
  if(path && /\.(md|markdown)$/i.test(path))setupSourceAnnotations(path,lines,box,body);
  document.body.append(box);
  box.show();
  let z=130;
  function front(){
    z=Math.max(z,...[...document.querySelectorAll('.source-preview-window')].map(item=>Number(item.style.zIndex)||130));
    box.style.zIndex=String(z+1);
  }
  front();
  const openCount=document.querySelectorAll('.source-preview-window').length-1;
  box.style.top=Math.max(8,Math.min(window.innerHeight-box.offsetHeight,(window.innerHeight-box.offsetHeight)/2+openCount*24.5))+'px';
  box.style.left=Math.max(8,Math.min(window.innerWidth-box.offsetWidth,(window.innerWidth-box.offsetWidth)/2+openCount*24.5))+'px';
  box.style.margin='0';
  box.focus({preventScroll:true});
  if(targetLine!==null)body.querySelector('.selected')?.scrollIntoView({block:'nearest'});

  let placement;
  function toggleZoom(){
    if(box.classList.contains('caption-minimized'))toggleMin();
    const max=box.classList.toggle('caption-maximized');
    if(max){placement=[box.style.left,box.style.top];box.style.left='8px';box.style.top='8px';}
    else if(placement)[box.style.left,box.style.top]=placement;
    zoom.setAttribute('aria-label',max?'还原':'最大化');
  }
  function toggleMin(){
    const min=box.classList.toggle('caption-minimized');
    mini.setAttribute('aria-label',min?'还原最小化':'最小化');
    if(min&&owner?.isConnected)owner.focus({preventScroll:true});else box.focus({preventScroll:true});
  }
  function showMenu(){
    const minimized=box.classList.contains('caption-minimized'),maximized=box.classList.contains('caption-maximized');
    const items=[['还原',minimized||maximized,()=>minimized?toggleMin():toggleZoom()],
      ['最小化',!minimized,toggleMin],['最大化',!maximized,toggleZoom],['关闭',true,()=>box.close()]];
    system.replaceChildren(...items.map(([name,enabled,perform])=>{
      const b=action(name,'',()=>{system.hidden=true;perform();});
      b.textContent=name;b.setAttribute('role','menuitem');b.disabled=!enabled;
      return b;
    }));
    system.hidden=false;
    system.querySelector('button:enabled')?.focus({preventScroll:true});
  }
  header.addEventListener('contextmenu',event=>{event.preventDefault();front();showMenu();});
  header.addEventListener('dblclick',event=>{if(!event.target.closest('button,.revision-system-menu'))toggleZoom();});
  let drag;
  header.addEventListener('pointerdown',event=>{
    front();
    if(event.button!==0||event.target.closest('button,.revision-system-menu')||box.classList.contains('caption-maximized'))return;
    const rect=box.getBoundingClientRect();
    drag={pointer:event.pointerId,x:event.clientX-rect.left,y:event.clientY-rect.top};
    header.setPointerCapture(event.pointerId);
  });
  header.addEventListener('pointermove',event=>{
    if(drag?.pointer!==event.pointerId)return;
    box.style.left=Math.max(0,Math.min(window.innerWidth-box.offsetWidth,event.clientX-drag.x))+'px';
    box.style.top=Math.max(0,Math.min(window.innerHeight-box.offsetHeight,event.clientY-drag.y))+'px';
  });
  header.addEventListener('lostpointercapture',()=>{drag=null;});
  box.addEventListener('pointerdown',front);
  box.addEventListener('keydown',event=>{
    if(event.key==='Escape'&&!system.hidden){
      event.preventDefault();event.stopPropagation();system.hidden=true;box.focus({preventScroll:true});
    }else if(event.key==='Tab'&&system.hidden&&!event.ctrlKey&&!event.metaKey&&!event.altKey){
      event.preventDefault();event.stopPropagation();body.focus({preventScroll:true});
    }
  });
  body.addEventListener('pointerdown',()=>{
    body.querySelector('.selected')?.classList.remove('selected');
  });
  box.addEventListener('close',()=>{
    const returnFocus=box.contains(document.activeElement)||document.activeElement===document.body;
    box.remove();
    if(returnFocus&&owner?.isConnected)owner.focus({preventScroll:true});
  });
  return box;
}
