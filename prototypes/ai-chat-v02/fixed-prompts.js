'use strict';
for (const dialog of document.querySelectorAll('dialog.fixed-prompt')) {
  const caption=document.createElement('header');
  caption.className='fixed-prompt-caption';
  const icon=document.createElement('img');icon.src=DATA.captionIcon;icon.alt='';
  const name=document.createElement('span');name.textContent=dialog.getAttribute('aria-label');
  const close=document.createElement('button');close.type='button';close.tabIndex=-1;close.className='fixed-prompt-close';
  close.setAttribute('aria-label','关闭');
  close.innerHTML='<svg viewBox="0 0 10 10" aria-hidden="true"><path d="M.5.5l9 9m0-9-9 9"/></svg>';
  close.onclick=()=>dialog.close();
  caption.append(icon,name,close);dialog.prepend(caption);
  const field=dialog.querySelector('form input');
  field?.addEventListener('paste',event=>{
    const text=event.clipboardData?.getData('text/plain');
    if(!text||!/[\r\n]/.test(text))return;
    event.preventDefault();
    const start=field.selectionStart,end=field.selectionEnd;
    const space=Math.max(0,field.maxLength-field.value.length+end-start);
    const first=text.split(/[\r\n]/,1)[0].slice(0,space).replace(/[\uD800-\uDBFF]$/,'');
    field.setRangeText(first,start,end,'select');
    field.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertFromPaste',data:first}));
  });
  dialog.addEventListener('keydown',event=>{
    if(event.isComposing||event.metaKey||event.ctrlKey||event.altKey)return;
    if(event.key==='Tab'){
      const controls=[...dialog.querySelectorAll('form input:enabled, .fixed-prompt-actions button:enabled')];
      if(!controls.length)return;
      const current=controls.indexOf(document.activeElement);
      const offset=event.shiftKey?-1:1;
      const start=current<0?(event.shiftKey?0:-1):current;
      const next=controls[(start+offset+controls.length)%controls.length];
      event.preventDefault();next.focus();
    }
  });
}
// The name dialog grows with the single-line editor, with 280 points as the minimum field width.
{
  const form=$('rename-dialog'), input=$('rename-title');
  const context=document.createElement('canvas').getContext('2d');
  window.fitRenamePrompt=()=>{
    context.font=getComputedStyle(input).font;
    let advance=0;
    for(const character of input.value){
      if(character.codePointAt(0)<=0x7f)advance+=6.5;
      else if(/\p{Script=Han}/u.test(character))advance+=13;
      else advance+=context.measureText(character).width;
    }
    form.style.width=(53+Math.max(280,Math.round(advance*2)/2+22))+'px';
  };
  input.addEventListener('input',window.fitRenamePrompt);
}
