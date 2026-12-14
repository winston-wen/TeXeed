'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const [reference, output = 'artifacts/composer-items-paired.json', fixture = 'empty'] = process.argv.slice(2);
const before = path.resolve(reference), after = path.join(__dirname,'index.html');

(async()=>{
  const browser=await chromium.launch({
    headless:true,args:['--enable-precise-memory-info'],
    ...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})
  });
  const phases=[['references','entries'],['attachments','attachments']];
  const sample=async file=>{
    const page=await browser.newPage({viewport:{width:900,height:700},deviceScaleFactor:2});
    try {
      await page.goto(pathToFileURL(file).href+'?preview=visual&test=1');
      if(['populated','pasted','paths','wheel','origin'].includes(fixture)){
        await page.addInitScript(fixture=>{
          const key='texeed-ai-baseline-v02-visual-test',state=JSON.parse(localStorage.getItem(key));
          const c=state.conversations.find(value=>value.id===state.active);
          c.draft='主草稿不动';
          c.entries=[
            {id:'source',number:1,title:'main.tex · 源码批注',question:'源码批注',sources:[{file:'main.tex',text:'合成源文'}],selected:true},
            {id:'pdf',number:2,title:'PDF 第 1 页',question:'PDF 批注',selected:true}
          ];
          const region=document.createElement('canvas');
          region.width=1600;region.height=1000;
          c.entries[1].pdf=[{page:3,image:region.toDataURL().split(',')[1]}];
          const canvas=document.createElement('canvas');canvas.width=36;canvas.height=16;
          canvas.getContext('2d').fillRect(0,0,36,16);
          c.prototypeAttachments=[{name:'sample.txt',size:6},{name:'参考资料/',size:0},{name:'thumb.png',size:18,thumbnail:canvas.toDataURL()}];
          if(fixture==='wheel'){
            c.entries=Array.from({length:12},(_,i)=>({id:'ref'+i,number:i+1,title:'main.tex',question:'批注',selected:true}));
            c.prototypeAttachments=Array.from({length:12},(_,i)=>({name:'file'+i+'.tex',size:6}));
          }
          if(fixture==='paths')c.prototypeAttachments=['image-84x52.png','capture_'+'long'.repeat(45)+'.txt',
            'C:/'+ 'long'.repeat(45)+'/OK/','prefixfolder/'+'开头Alpha🌱'.repeat(20)+'复核End/'].map(name=>({name}));
          if(fixture==='origin')c.prototypeAttachments=[{name:'答案.tex',formOrigin:'来自 AI 表单 · 练习 · 第 3 轮 · file1\n用途：提交答案'}];
          if(fixture==='pasted')c.prototypeAttachments=[[84,52],[800,80]].map(([width,height])=>{
            canvas.width=width;canvas.height=height;
            return {name:'粘贴的图片',pastedImages:[canvas.toDataURL()]};
          });
          localStorage.setItem(key,JSON.stringify(state));
        },fixture);
        await page.reload();
      }
      await page.evaluate(()=>document.fonts.ready);
      return await page.evaluate(async ({phases,fixture})=>{
        const by = id=>document.getElementById(id);
        const next = ()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
        const values={};
        for(const [phase,name] of phases){
          const popup=by(name+'-dialog'),anchor=by(name+'-button');
          anchor.focus();
          const heap=performance.memory.usedJSHeapSize,start=performance.now();
          anchor.click();
          const dispatchMs=performance.now()-start;
          if(fixture==='pasted')await Promise.all([...popup.querySelectorAll('img')].map(img=>img.decode()));
          await next();
          values[phase]={dispatchMs,settledMs:performance.now()-start,
            heapDelta:performance.memory.usedJSHeapSize-heap,
            controls:[...popup.querySelectorAll('button,input,textarea')].filter(el=>el.getClientRects().length).length,
            width:popup.getBoundingClientRect().width,height:popup.getBoundingClientRect().height};
          if(!values[phase].width||!values[phase].controls)throw Error('Missing popup or controls: '+phase);
          if(phase==='references'&&fixture==='populated'){
            const pdf=popup.querySelector('[data-preview=pdf]');
            const initialPDF=performance.memory.usedJSHeapSize,startPDF=performance.now();
            pdf.click();
            const dispatchPDF=performance.now()-startPDF;
            const region=popup.querySelector('.entry-context-body img');
            await region.decode();
            region.scrollIntoView({block:'center'});
            await next();
            const countVisible=root=>[...root.querySelectorAll('button,input,textarea,[role=button]')].filter(el=>el.getClientRects().length).length;
            values.pdf={dispatchMs:dispatchPDF,settledMs:performance.now()-startPDF,
              heapDelta:performance.memory.usedJSHeapSize-initialPDF,controls:countVisible(popup)};
            const initialPreview=performance.memory.usedJSHeapSize,startPreview=performance.now();
            region.click();
            const dispatchPreview=performance.now()-startPreview;
            const modal=by('image-viewer');
            if(modal.open)await by('image-preview').decode();
            await next();
            values.preview={dispatchMs:dispatchPreview,settledMs:performance.now()-startPreview,
              heapDelta:performance.memory.usedJSHeapSize-initialPreview,controls:countVisible(modal)};
            if(modal.open)by('image-close').click();
            await next();
            pdf.click();
            by('entries').scrollTop=0;
            await next();
            const button=popup.querySelector('[data-preview=source]');
            const base=performance.memory.usedJSHeapSize,begin=performance.now();
            button.click();
            const delay=performance.now()-begin;
            await next();
            values.expand={dispatchMs:delay,settledMs:performance.now()-begin,heapDelta:performance.memory.usedJSHeapSize-base,
              controls:[...popup.querySelectorAll('button,input,textarea,[role=textbox]')].filter(el=>el.getClientRects().length).length};
            button.click();
            await next();
            const note=popup.querySelector('[data-question=source]');
            note.focus();
            const canvas=document.createElement('canvas');
            canvas.width=84;canvas.height=52;
            const blob=await new Promise(ok=>canvas.toBlob(ok));
            const clipboardData=new DataTransfer();
            clipboardData.items.add(new File([blob],'comment.png',{type:'image/png'}));
            const initial=performance.memory.usedJSHeapSize,started=performance.now();
            note.dispatchEvent(new ClipboardEvent('paste',{clipboardData,bubbles:true,cancelable:true}));
            const sync=performance.now()-started;
            await next();
            const image=popup.querySelector('.entry-images img');
            if(!image)throw Error('Picture not mounted');
            await image.decode();
            const box=image.getBoundingClientRect();
            values.paste={dispatchMs:sync,settledMs:performance.now()-started,heapDelta:performance.memory.usedJSHeapSize-initial,
              controls:[...popup.querySelectorAll('button,input,textarea,[role=button]')].filter(el=>el.getClientRects().length).length,
              width:box.width,height:box.height};
          }
          if(fixture==='wheel'){
            const list=popup.querySelector('.entries-scroll');
            const tick=new WheelEvent('wheel',{deltaY:120,cancelable:true,bubbles:true});
            const bytes=performance.memory.usedJSHeapSize,at=performance.now();
            list.dispatchEvent(tick);
            list.dispatchEvent(tick);
            const elapsed=performance.now()-at;
            await next();
            const item=list.getBoundingClientRect();
            values[phase+'Wheel']={dispatchMs:elapsed,settledMs:performance.now()-at,
              heapDelta:performance.memory.usedJSHeapSize-bytes,offset:list.scrollTop,
              controls:[...list.querySelectorAll('button,input,textarea')].filter(el=>{
                const r=el.getBoundingClientRect();
                return r.height && r.bottom>item.top && r.top<item.bottom;
              }).length};
          }
          by('close-'+name).click();
          await next();
        }
        return values;
      },{phases,fixture});
    } finally {await page.close();}
  };
  try {
    const pairs=[];
    for(let n=0;n<8;n++){
      const pair={};
      for (const label of (n%2===0?['before','after']:['after','before']))pair[label]=await sample(label==='before'?before:after);
      if(n)pairs.push(pair);
    }
    fs.writeFileSync(output,JSON.stringify({browser:browser.version(),viewport:[900,700],fixture,warmupPairs:1,settleFrames:2,pairs},null,2)+'\n');
    console.log('PASS two popup opening pairs');
  } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
