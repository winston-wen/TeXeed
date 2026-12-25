'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({headless:true,
    ...(process.env.TEXEED_BROWSER_PATH ? {executablePath:process.env.TEXEED_BROWSER_PATH} : {})});
  try {
    const page = await browser.newPage({viewport:{width:900,height:700},deviceScaleFactor:2});
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');
    await page.addInitScript(()=>{
      if(sessionStorage.getItem('seeded-populated-items'))return;
      sessionStorage.setItem('seeded-populated-items','true');
      const key='texeed-ai-baseline-v02-visual-test',state=JSON.parse(localStorage.getItem(key));
      const c=state.conversations.find(value=>value.id===state.active);
      c.draft='主草稿不动';
      c.entries=[
        {id:'source',number:1,title:'main.tex · 源码批注',question:'源码批注',sources:[{file:'main.tex',text:'合成源文'}],selected:true},
        {id:'pdf',number:2,title:'第十二章 🌱 Review notes — 混排检验：正文引文、术语与 figure captions，Appendix A.2 补录独立标题及边界确认—最终保存副本',question:'PDF 批注',pdf:[2,2,1].map(page=>({page,image:'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII='})),selected:true}
      ];
      const region=document.createElement('canvas');
      region.width=1600;region.height=1000;
      c.entries[1].pdf[0].image=region.toDataURL().split(',')[1];
      const canvas=document.createElement('canvas');canvas.width=36;canvas.height=16;
      canvas.getContext('2d').fillRect(0,0,36,16);
      c.prototypeAttachments=[{name:'sample.txt',size:6},{name:'参考资料/',size:0},{name:'thumb.png',size:18,thumbnail:canvas.toDataURL()}];
      localStorage.setItem(key,JSON.stringify(state));
    });
    await page.reload();
    const focus=()=>page.evaluate(()=>document.activeElement.id||document.activeElement.dataset.question||document.activeElement.dataset.select||document.activeElement.tagName);
    const open=id=>page.locator('#'+id).evaluate(n=>n.matches(':popover-open'));
    await page.locator('#entries-button').click();
    assert.equal(await focus(),'entries-button');
    const heading=page.locator('#entries-heading');
    const arrow=heading.locator('path');
    assert.equal(await arrow.getAttribute('d'),'M0 0L4 4L0 8');
    await heading.click();
    assert.equal(await focus(),'entries-heading');
    assert.equal(await page.locator('#entries').isVisible(),false);
    await page.keyboard.press('Tab');
    assert.equal(await focus(),'close-entries');
    await page.keyboard.press('Shift+Tab');
    assert.equal(await focus(),'entries-heading');
    await page.keyboard.press('Space');
    await page.keyboard.press('Escape');
    assert.equal(await focus(),'entries-heading');
    assert.equal(await page.locator('#entries').isVisible(),true);
    await page.keyboard.press('Tab');
    assert.equal(await focus(),'entries');
    for(const field of ['remove','select','preview','question']){
      await page.keyboard.press('Tab');
      assert(await page.locator('[data-'+field+'=source]').evaluate(n=>n===document.activeElement),field);
    }
    await page.keyboard.press('Control+Tab');
    assert.ok(await page.locator('[data-entry=source] .entry-images').evaluate(el=>document.activeElement===el));
    await page.keyboard.press('Shift+Tab');
    assert.equal(await focus(),'source');
    await page.keyboard.press('Control+Shift+Tab');
    assert.ok(await page.locator('[data-preview=source]').evaluate(el=>document.activeElement===el));
    await page.locator('.entry-title').first().click();
    assert.equal(await focus(),'entries');
    assert(await page.locator('[data-select=source]').isChecked());
    assert.equal(await page.locator('[data-preview=source]').getAttribute('aria-expanded'),'false');
    await page.locator('#entries-button').focus();
    await page.keyboard.press('Tab');
    assert.equal(await focus(),'attachments-button');
    await page.keyboard.press('Shift+Tab');
    await page.keyboard.press('Shift+Tab');
    assert.equal(await focus(),'permission');
    assert.equal(await open('entries-dialog'),true);
    const r=await page.evaluate(()=>{
      const popup=document.querySelector('#entries-dialog').getBoundingClientRect();
      const rect=s=>{const t=document.querySelector(s).getBoundingClientRect();return [t.x-popup.x,t.y-popup.y,t.width,t.height];};
      return {height:popup.height, title:rect('.entry-title'), remove:rect('[data-remove=source]'), checkbox:rect('[data-select=source]'), first:rect('[data-question=source]'),second:rect('[data-question=pdf]')};
    });
    const equalPosition=(got,expected)=>assert(got.every((v,i)=>Math.abs(v-expected[i])<0.2),JSON.stringify({got,expected}));
    assert(Math.abs(r.height-266.24)<1.15,JSON.stringify(r));
    equalPosition(r.title,[36,77.58,399.11,17.29]);
    equalPosition(r.remove,[438.11,76.58,22.89,19.29]);
    assert(await page.locator('.entry-title').last().evaluate(n=>
      n.textContent==='#2 · '+n.title && n.scrollWidth>n.clientWidth && getComputedStyle(n).textOverflow==='ellipsis'));
    equalPosition(r.checkbox,[16,79.23,20,14]);
    equalPosition(r.first,[16,123.16,448,30.25]);
    equalPosition(r.second,[16,212.99,448,30.25]);
    await page.locator('[data-select=source]').click();
    assert.equal(await focus(),'source');
    await page.keyboard.press('Escape');
    assert.equal(await open('entries-dialog'),true);
    assert.equal(await focus(),'source');
    await page.keyboard.press('Tab');
    await page.evaluate(()=>document.documentElement.dataset.theme='light');
    const contextFocus=page.locator('[data-preview=source] .items-focus');
    assert.ok(await contextFocus.isVisible());
    await page.keyboard.press('Enter');
    assert.ok(await contextFocus.isVisible());
    assert.match(await page.locator('[data-entry=source] .entry-context-body').innerText(), /合成源文/);
    const formulas=await page.evaluate(()=>{
      const fixture=document.createElement('div');
      document.body.append(fixture);
      fixture.innerHTML=['x','x+'.repeat(100)+'x'].map(tex=>referenceContextHtml({preview:{kind:'formula',tex,number:'3'}})).join('');
      fitReferenceFormulas(fixture);
      const result=[fixture.querySelectorAll('.reference-formula .math').length,fixture.querySelector('.branch-reference-excerpt')?.textContent];
      fixture.remove();
      return result;
    });
    assert.deepEqual(formulas,[1,'公式 (3)']);
    for(const [theme,ink,muted] of [['light','rgb(31, 35, 40)','rgb(101, 109, 118)'],['dark','rgb(255, 241, 243)','rgb(195, 183, 184)']]){
      const colors=await page.locator('[data-entry=source]').evaluate((row,theme)=>{
        document.documentElement.dataset.theme=theme;
        return ['.reference-caption','.reference-original','.branch-reference-state'].map(s=>getComputedStyle(row.querySelector(s)).color);
      },theme);
      assert.deepEqual(colors,[ink,ink,muted]);
    }
    const original=page.locator('.reference-original');
    await original.hover();
    assert.equal(await original.evaluate(n=>getComputedStyle(n).borderColor),'rgb(126, 180, 234)');
    assert.ok(Math.abs((await original.boundingBox()).height-31.29)<0.1);
    assert.equal(await page.locator('[data-entry=source] .branch-reference-state').innerText(),'待提交');
    for(let i=1;i<=5;i++){
      await page.keyboard.press('Tab');
      if(i===3){
        await page.keyboard.press('Escape');
        assert.ok(await original.evaluate(el=>el===document.activeElement));
        assert.equal(await original.evaluate(n=>getComputedStyle(n).borderColor),'rgb(86, 157, 229)');
      }
      if(i===5)assert.equal(await focus(),'source');
    }
    const checkRemove=async (target,width)=>{
      for(const [theme,line,ink] of [
        ['light','rgb(208, 215, 222)','rgb(31, 35, 40)'],
        ['dark','rgb(64, 56, 56)','rgb(255, 241, 243)']
      ]){
        const actual=await target.evaluate((el,theme)=>{
          document.documentElement.dataset.theme=theme;
          const s=getComputedStyle(el);
          return [s.borderTopColor,s.color,s.borderTopWidth,s.borderRadius,el.getBoundingClientRect().width];
        },theme);
        assert.deepEqual(actual.slice(0,4),[line,ink,'1px','4px']);
        assert.ok(Math.abs(actual[4]-width)<0.05);
      }
    };
    await checkRemove(page.locator('.entry-remove').first(),22.89);
    const activeNote=page.locator('[data-question=source]');
    for(const field of [original,activeNote]){
      assert.deepEqual(await field.evaluate(n=>{
        const style=getComputedStyle(n);
        return [style.paddingLeft,style.paddingRight,style.paddingTop,style.borderLeftWidth];
      }),['10px','10px','6px','1px']);
    }
    const start=await original.evaluate(n=>{
      const range=document.createRange();
      range.setStart(n.firstChild,1);
      range.setEnd(n.firstChild,3);
      const r=range.getBoundingClientRect();
      return [r.left,r.right,r.y+r.height/2];
    });
    await page.mouse.move(start[0]+1,start[2]);
    await page.mouse.down();
    await page.mouse.move(start[1]-1,start[2],{steps:5});
    await page.mouse.up();
    assert.equal(await page.evaluate(()=>getSelection().toString()),'成源');
    assert(await original.evaluate(n=>document.activeElement===n));
    for(const key of ['Control+x','Control+v','Enter','Escape']){
      await page.keyboard.press(key);
      assert.equal(await page.evaluate(()=>getSelection().toString()),'成源');
      assert.equal(await original.textContent(),'合成源文');
    }
    await page.keyboard.press('Control+a');
    assert.equal(await page.evaluate(()=>getSelection().toString()),'合成源文');
    assert.equal(await original.evaluate(n=>getComputedStyle(n,'::selection').backgroundColor),'rgb(168, 199, 250)');
    await page.keyboard.press('Shift+Tab');
    assert.equal(await original.evaluate(n=>getComputedStyle(n,'::selection').backgroundColor),'rgba(0, 0, 0, 0)');
    assert(await original.evaluate(n=>n.parentElement===document.activeElement));
    await activeNote.click({position:{x:24,y:14}});
    assert.equal(await activeNote.evaluate(n=>n.selectionStart),1);
    for(const key of ['Tab','Shift+Tab']){
      await activeNote.evaluate(n=>n.setSelectionRange(1,2));
      await page.keyboard.press(key);
      assert.equal(await activeNote.inputValue(),'源\t批注');
      assert.equal(await focus(),'source');
      await activeNote.fill('源码批注');
    }
    await page.locator('[data-preview=pdf]').click();
    const pages=page.locator('[data-entry=pdf] .entry-context-body');
    assert.deepEqual(await pages.locator('div:nth-child(3) > div').allTextContents(),['PDF 第 2 页','PDF 第 2 页','PDF 第 1 页']);
    assert.equal(await pages.locator('img').count(),3);
    const region=pages.getByRole('button',{name:'查看图片 · PDF 第 2 页圈选区域'}).first();
    await region.evaluate(image=>image.decode());
    await region.scrollIntoViewIfNeeded();
    const center=await region.boundingBox();
    const offset=await page.locator('#entries').evaluate(n=>n.scrollTop);
    assert.ok(offset>0);
    await page.mouse.move(center.x+center.width/2,center.y+center.height/2);
    await page.mouse.down();
    assert.equal(await focus(),'entries');
    assert.equal(await page.locator('#image-viewer').isVisible(),false);
    await page.mouse.up();
    await page.locator('#image-viewer').waitFor({state:'visible'});
    assert.equal(await focus(),'image-close');
    assert.equal(await page.locator('#image-title').textContent(),'PDF 第 2 页圈选区域');
    await page.locator('#image-actual').click();
    assert.equal((await page.locator('#image-preview').boundingBox()).width,1600);
    await page.locator('#image-fit').click();
    await page.keyboard.press('Escape');
    await page.locator('#image-viewer').waitFor({state:'hidden'});
    assert.ok(await open('entries-dialog'));
    assert.ok(await region.evaluate(n=>document.activeElement===n));
    assert.equal(await page.locator('#entries').evaluate(n=>n.scrollTop),offset);
    await page.keyboard.press('Space');
    await page.locator('#image-viewer').waitFor({state:'visible'});
    await page.locator('#image-close').click();
    await page.locator('#image-viewer').waitFor({state:'hidden'});
    assert.ok(await open('entries-dialog'));
    await page.locator('[data-preview=pdf]').click();
    await page.locator('[data-preview=source]').click();
    const note=page.locator('[data-question=source]');
    const border=()=>note.evaluate(el=>getComputedStyle(el).borderTopColor);
    for(const [theme,normal] of [['light','rgb(208, 215, 222)'],['dark','rgb(64, 56, 56)']]){
      await page.evaluate(theme=>document.documentElement.dataset.theme=theme,theme);
      await page.mouse.move(0,0);
      await note.blur();
      assert.equal(await border(),normal);
      await note.hover();
      assert.equal(await border(),'rgb(126, 180, 234)');
      await note.click();
      assert.equal(await border(),'rgb(86, 157, 229)');
      await page.mouse.move(0,0);
      assert.equal(await border(),'rgb(86, 157, 229)');
      assert.equal(await note.evaluate(el=>getComputedStyle(el).borderRadius),'0px');
      await note.blur();
      assert.equal(await border(),normal);
    }
    for(const [lines,height] of [[2,46.50],[10,140],[1,30.25]]){
      await note.fill(Array(lines).fill('行').join('\n'));
      assert.ok(Math.abs((await note.boundingBox()).height-height)<0.1);
    }
    const pasted=page.locator('.comment-picture img');
    for(const [width,height] of [[84,52],[360,240],[800,80]]){
      await note.evaluate(async (el,[width,height])=>{
        const canvas=document.createElement('canvas');
        canvas.width=width;canvas.height=height;
        const blob=await new Promise(ok=>canvas.toBlob(ok));
        const data=new DataTransfer();
        data.items.add(new File([blob],'comment.png',{type:'image/png'}));
        el.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}));
      },[width,height]);
      await pasted.nth([84,360,800].indexOf(width)).waitFor();
    }
    await pasted.evaluateAll(images=>Promise.all(images.map(i=>i.decode())));
    const frames=await pasted.evaluateAll(images=>images.map(i=>i.getBoundingClientRect().toJSON()));
    assert.ok(Math.abs(frames[0].width-226.15)<0.1&&Math.abs(frames[1].width-210)<0.1);
    assert.ok(Math.abs(frames[1].y-frames[0].y-146)<0.1);
    await pasted.first().click();
    assert.equal(await focus(),'entries');
    await checkRemove(page.locator('[data-remove-picture]').first(),18.89);
    for(const count of [2,1,0]){
      await page.locator('[data-remove-picture]').first().click();
      assert.equal(await pasted.count(),count);
      assert.equal(await open('entries-dialog'),true);
    }
    assert.equal(await note.inputValue(),'行');
    await page.locator('[data-question=source]').fill('源码批注甲');
    await page.locator('[data-question=pdf]').fill('PDF 批注乙');
    await page.keyboard.press('Escape');
    assert.equal(await open('entries-dialog'),true);
    assert.equal(await focus(),'pdf');
    // An inside click has released the initial capture, so this pointer click switches immediately.
    await page.locator('#attachments-button').click();
    assert.equal(await open('entries-dialog'),false);
    assert.equal(await open('attachments-dialog'),true);
    const files=await page.evaluate(()=>{
      const root=document.getElementById('attachments-dialog').getBoundingClientRect();
      const relative=s=>{const rect=document.querySelector(s).getBoundingClientRect();return [rect.x-root.x,rect.y-root.y,rect.width,rect.height];};
      return {height:root.height,file:relative('[data-attachment-selection="0"]'),folder:relative('[data-attachment-selection="1"]'),image:relative('#attachments-list img')};
    });
    equalPosition([files.height],[196.16]);
    equalPosition(files.file,[15,73.58,20,14]);
    equalPosition(files.folder,[15,105.87,20,14]);
    const glyph=page.locator('#attachments-list .item-check').first();
    assert.equal(await glyph.locator('path').getAttribute('d'),'M3 7L6 10L11 3');
    assert.equal(await glyph.locator('rect').last().getAttribute('stroke-dasharray'),'1 2');
    assert.equal(await glyph.locator('rect').last().isVisible(),false);
    assert.equal(await glyph.locator('path').isVisible(),true);
    equalPosition(files.image,[35,148.16,36,16]);
    await page.keyboard.press('Tab');
    assert.equal(await focus(),'model');
    await page.keyboard.press('Shift+Tab');
    assert.equal(await focus(),'attachments-button');
    const file=page.locator('[data-attachment-selection="0"]');
    const closeButton=page.locator('#close-attachments');
    await closeButton.hover();
    await page.mouse.down();
    assert.equal(await closeButton.evaluate(n=>getComputedStyle(n).opacity),'0.7');
    const closeBox=await closeButton.boundingBox();
    await page.mouse.move(closeBox.x-10,closeBox.y+10);
    assert.equal(await closeButton.evaluate(n=>getComputedStyle(n).opacity),'1');
    await page.mouse.up();
    assert.equal(await open('attachments-dialog'),true);
    assert.equal(await focus(),'close-attachments');
    await page.keyboard.press('Tab');
    await page.keyboard.press('Shift+Tab');
    const doneRing=page.locator('#close-attachments .items-focus');
    equalPosition([(await doneRing.boundingBox()).width,(await doneRing.boundingBox()).height],[50,29.29]);
    await page.keyboard.press('Tab');
    await page.keyboard.press('Tab');
    assert.equal(await file.evaluate(el=>document.activeElement===el),true);
    assert.equal(await glyph.locator('rect').last().isVisible(),true);
    await page.keyboard.down('Space');
    assert.equal(await file.isChecked(),true);
    await page.keyboard.up('Space');
    assert.equal(await file.isChecked(),false);
    assert.equal(await glyph.locator('path').isVisible(),false);
    await file.click();
    assert.equal(await glyph.locator('rect').last().isVisible(),false);
    await file.click();
    assert.equal(await file.isChecked(),false);
    await page.keyboard.press('Escape');
    assert.equal(await file.evaluate(n=>document.activeElement===n),true);
    assert.equal(await open('attachments-dialog'),true);
    await page.locator('#close-attachments').focus();
    await page.keyboard.down('Space');
    assert.equal(await open('attachments-dialog'),true);
    await page.keyboard.press('Tab');
    await page.keyboard.up('Space');
    assert.equal(await open('attachments-dialog'),true);
    await page.keyboard.press('Shift+Tab');
    await page.keyboard.down('Enter');
    assert.equal(await open('attachments-dialog'),false);
    await page.keyboard.up('Enter');
    await page.locator('#attachments-button').click();
    await page.locator('#close-attachments').focus();
    await page.keyboard.down('Space');
    assert.equal(await open('attachments-dialog'),true);
    await page.keyboard.up('Space');
    assert.equal(await open('attachments-dialog'),false);
    assert.equal(await focus(),'BODY');
    await page.reload();
    assert.equal(await page.locator('#composer').inputValue(),'主草稿不动');
    await page.locator('#entries-button').click();
    assert.equal(await page.locator('[data-question=source]').inputValue(),'源码批注甲');
    assert.equal(await page.locator('[data-question=pdf]').inputValue(),'PDF 批注乙');
    assert.equal(await page.locator('[data-select=source]').isChecked(),false);
    const confirm=page.locator('[data-question=pdf]');
    await confirm.press('Control+Enter');
    assert.equal(await open('entries-dialog'),false);
    await page.locator('#composer').evaluate(async el=>{
      const canvas=document.createElement('canvas');
      canvas.width=84;canvas.height=52;
      const data=new DataTransfer();
      data.items.add(new File([await new Promise(resolve=>canvas.toBlob(resolve))],'picture.png',{type:'image/png'}));
      el.dispatchEvent(new ClipboardEvent('paste',{clipboardData:data,bubbles:true,cancelable:true}));
    });
    await page.getByText('附件 · 4',{exact:true}).waitFor();
    await page.reload();
    await page.locator('#attachments-button').click();
    const picture=page.locator('#attachments-list .comment-picture img');
    await picture.evaluate(n=>n.decode());
    const frame=await picture.boundingBox();
    equalPosition([frame.width,frame.height],[226.15,140]);
    await checkRemove(page.locator('#attachments-list .attachment-files button').first(),20.89);
    await checkRemove(page.locator('#attachments-list [data-image]').first(),18.89);
    await picture.click();
    assert.equal(await focus(),'attachments-list');
    await page.locator('#close-attachments').focus();
    for(let i=0;i<14;i++)await page.keyboard.press('Tab');
    assert(await page.locator('#attachments-list [data-image]').evaluate(n=>document.activeElement===n));
    await page.keyboard.press('Space');
    assert.equal(await open('attachments-dialog'),true);
    assert.equal(await picture.count(),0);
    assert.equal(await page.locator('#composer').inputValue(),'主草稿不动');
    await page.locator('#close-attachments').click();
    await page.locator('#send').click();
    const request=await page.evaluate(()=>{
      const s=JSON.parse(localStorage.getItem('texeed-ai-baseline-v02-visual-test'));
      const c=s.conversations.find(x=>x.id===s.active);
      const body=c.bodyKey?JSON.parse(localStorage.getItem(c.bodyKey)):c;
      return {files:body.turns.at(-1).request.prototypeAttachments?.map(x=>x.name),remaining:c.prototypeAttachments?.map(x=>x.name)};
    });
    assert.deepEqual(request,{files:['参考资料/','thumb.png'],remaining:['sample.txt']});
    await page.evaluate(()=>{
      const key='texeed-ai-baseline-v02-visual-test',state=JSON.parse(localStorage.getItem(key));
      const c=state.conversations.find(value=>value.id===state.active);
      const pastedImages=[[84,52],[800,80]].map(([width,height])=>{
        const canvas=document.createElement('canvas');
        canvas.width=width;canvas.height=height;
        return canvas.toDataURL();
      });
      c.prototypeAttachments=[{name:'粘贴的图片',pastedImages,selected:false}];
      localStorage.setItem(key,JSON.stringify(state));
    });
    await page.reload();
    await page.locator('#attachments-button').click();
    assert.equal(await page.locator('#attachments-button').textContent(),'附件 · 2');
    await picture.evaluateAll(images=>Promise.all(images.map(img=>img.decode())));
    const y=()=>picture.last().evaluate(img=>img.getBoundingClientRect().top-document.querySelector('#attachments-dialog').getBoundingClientRect().top);
    const title=await page.locator('.attachment-picture-title').boundingBox();
    equalPosition([title.height,(await picture.first().boundingBox()).y-title.y],[17.29,23.29]);
    const before=await y();
    const remove=page.locator('#attachments-list [data-image]');
    await remove.first().focus();
    await page.keyboard.press('Enter');
    assert.equal(await focus(),'BODY');
    assert.equal(await open('attachments-dialog'),true);
    await picture.evaluate(n=>n.decode());
    equalPosition([before,await y()],[242.87,96.87]);
    assert.equal(await page.locator('#attachments-button').textContent(),'附件 · 1');
    assert.equal(await page.locator('[data-attachment-selection]').isChecked(),false);
    await remove.click();
    assert.equal(await page.locator('#attachments-button').textContent(),'附件 · 0');
    assert.equal(await open('attachments-dialog'),true);
    equalPosition([(await page.locator('#attachments-dialog').boundingBox()).height],[82.58]);
    await page.evaluate(()=>{
      const key='texeed-ai-baseline-v02-visual-test',state=JSON.parse(localStorage.getItem(key));
      const c=state.conversations.find(value=>value.id===state.active);
      c.prototypeAttachments=[{name:'答案.tex',formOrigin:'来自 AI 表单 · 练习 · 第 3 轮 · file1\n用途：提交答案'}];
      localStorage.setItem(key,JSON.stringify(state));
    });
    await page.reload();
    await page.locator('#attachments-button').click();
    const origin=await page.locator('.attachment-origin').boundingBox();
    equalPosition([origin.height,(await page.locator('.attachment-files').boundingBox()).y-origin.y],[34.58,38.58]);
    await page.evaluate(()=>{
      const key='texeed-ai-baseline-v02-visual-test',state=JSON.parse(localStorage.getItem(key));
      const c=state.conversations.find(value=>value.id===state.active);
      c.prototypeAttachments=['image-84x52.png','capture_'+'long'.repeat(45)+'.txt',
        'C:\\'+'long'.repeat(45)+'\\OK\\','prefixfolder/'+'开头Alpha🌱'.repeat(20)+'复核End/'].map(name=>({name}));
      localStorage.setItem(key,JSON.stringify(state));
    });
    await page.reload();
    await page.locator('#attachments-button').click();
    for(const width of [860,380,860]){
      await page.evaluate(width=>{
        const chat=document.querySelector('#chat');
        chat.style.width=width+'px';
        chat.style.maxWidth=width+'px';
        positionComposerItems();
      },width);
      await page.locator('.path-leaf.clipped').waitFor();
      const paths=await page.locator('.attachment-path').evaluateAll(labels=>labels.map(label=>{
        const [prefix,separator,leaf,end]=label.children,box=n=>n.getBoundingClientRect();
        return {original:label.title,text:label.textContent,visible:box(label).width,prefix:box(prefix).width,
         trimmed:prefix.scrollWidth>prefix.clientWidth,clipped:leaf.classList.contains('clipped'),separator:separator.textContent,
         leaf:leaf.textContent,end:end.textContent,gap:box(end).left-box(leaf).right,edge:box(leaf).right-box(leaf.firstChild).right};
      }));
      assert(paths.every(p=>p.original===p.text));
      for(const [theme,color] of [['light','rgb(31, 35, 40)'],['dark','rgb(255, 241, 243)']]){
        const inks=await page.locator('.attachment-path').evaluateAll((labels,theme)=>{
          document.documentElement.dataset.theme=theme;
          return labels.flatMap(label=>[...Array.from(label.children,part=>getComputedStyle(part).color),
            getComputedStyle(label.querySelector('.path-leaf'),'::after').color]);
        },theme);
        assert.deepEqual([...new Set(inks)],[color]);
      }
      assert(paths[1].trimmed&&!paths[1].clipped);
      assert(paths[2].trimmed&&!paths[2].clipped&&paths[2].leaf==='OK'&&paths[2].end==='\\');
      assert(paths[3].clipped&&paths[3].end==='/'&&paths[3].separator==='/');
      equalPosition([paths[3].prefix,paths[3].gap,paths[3].edge,paths[3].visible],[34,0,0,width===860?403.11:279.11]);
      await page.locator('.attachment-path').last().click();
      assert.equal(await focus(),'attachments-list');
    }
    await page.locator('#close-attachments').click();
    await page.evaluate(()=>{
      const c=current();
      c.entries=[{id:'one',title:'源码',quote:'合成答复 abc 012',question:'源码批注',selected:true}];
      c.prototypeAttachments=[];
      appendAttachments(c,[{name:'sample.txt',size:1}]);
      c.entries.push({id:'three',number:c.next++,title:'PDF',question:'保留草稿',selected:true});
      renderEntries();
      persist();
    });
    await page.reload();
    await page.locator('#entries-button').click();
    const titles=()=>page.locator('.entry-title').allTextContents();
    assert.deepEqual(await titles(),['#1 · 源码','#3 · PDF']);
    await page.locator('[data-preview=one]').click();
    const excerpt=page.locator('[data-entry=one] .branch-reference-excerpt');
    await excerpt.click();
    assert.equal(await focus(),'entries');
    assert.equal(await excerpt.evaluate(n=>getComputedStyle(n).userSelect),'none');
    await page.locator('#close-entries').click();
    await page.locator('#attachments-button').click();
    await page.locator('[data-remove-attachment]').first().click();
    assert(await open('attachments-dialog'));
    await page.locator('#close-attachments').click();
    await page.locator('#entries-button').click();
    assert.deepEqual(await titles(),['#1 · 源码','#2 · PDF']);
    await page.locator('[data-remove=one]').click();
    assert.deepEqual(await titles(),['#1 · PDF']);
    await page.reload();
    await page.locator('#entries-button').click();
    assert.deepEqual(await titles(),['#1 · PDF']);
    assert.equal(await page.locator('[data-question=three]').inputValue(),'保留草稿');
    assert.deepEqual(errors,[]);
    console.log('PASS populated item geometry, built-in focus, direct switch, durable inline notes and selected attachments');
  } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
