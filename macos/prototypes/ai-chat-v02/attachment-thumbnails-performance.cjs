'use strict';
const fs=require('node:fs'),path=require('node:path'),{pathToFileURL}=require('node:url');
const {chromium}=require(process.env.TEXEED_PLAYWRIGHT_PATH||'playwright');
const pixel='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/6X7v1cAAAAASUVORK5CYII=';

async function measure(browser,index,grouped){
  const samples=[],page=await browser.newPage({viewport:{width:850,height:650}});
  const session=await page.context().newCDPSession(page);
  try {
    await page.goto(pathToFileURL(path.resolve(index)).href+'?test=1');
    for(let i=-2;i<7;i++){
      await page.evaluate(({pixel,grouped})=>{
        const fixture=branchDemo.makeFixture(1,0),c=fixture.sessions[0];
        c.draft='保留草稿';c.attachments=[
          {id:'image',name:'tiny.png',path:'tiny.png',type:'image/png',data:'data:image/png;base64,'+pixel},
          {id:'legacy',name:'legacy.png',path:'legacy.png',type:'image/png',data:'data:image/png;base64,'+pixel},
          {id:'broken',name:'broken.png',path:'broken.png',type:'image/png',data:'data:image/png;base64,invalid'},
          {id:'path',name:'tiny.png',path:'images/tiny.png',referenceKind:'file'},
          {id:'dir',name:'empty',path:'empty/',referenceKind:'directory'}];
        if(grouped){
          for(const file of [c.attachments[0],c.attachments[4]])file.batchId='mixed';
          c.attachments.unshift({id:'earlier',name:'earlier.txt',path:'earlier.txt',type:'text/plain',data:'data:text/plain;base64,b2xk'});
        }
        branchDemo.setState(fixture);
      },{pixel,grouped});
      await session.send('HeapProfiler.collectGarbage');
      await session.send('HeapProfiler.startSampling',{samplingInterval:4096,includeObjectsCollectedByMajorGC:true,includeObjectsCollectedByMinorGC:true});
      const sample=await page.evaluate(async()=>{
        const images=()=>[...document.querySelectorAll('#attachment-list img')];
        const frames=()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
        const hiddenBefore=images().length;
        const start=performance.now();document.querySelector('#attachments-toggle').click();
        const dispatchMs=performance.now()-start;
        await frames();
        const openMs=performance.now()-start,decodedImages=images().filter(img=>img.naturalWidth>0).length;
        const controls=[...document.querySelectorAll('#attachments-panel :is(button,input)')].filter(el=>el.getClientRects().length>0).length;
        document.querySelector('#attachments-close').click();await frames();
        return {dispatchMs,openMs,controls,decodedImages,hiddenBefore,remainingAfterClose:images().length};
      });
      const {profile}=await session.send('HeapProfiler.stopSampling');
      if(i>=0)samples.push({...sample,sampledBytes:profile.samples.reduce((sum,row)=>sum+row.size,0)});
    }
  }finally{await page.close();}
  return samples;
}

(async()=>{
  const [baseline,before,output]=process.argv.slice(2);
  const grouped=process.argv.includes('--grouped');
  const browser=await chromium.launch({headless:true,executablePath:process.env.TEXEED_BROWSER_PATH});
  try {
    const report={baseline,browser:browser.version(),viewport:[850,650],
      scenario:'Open and close the main attachment popup containing two valid snapshots, a damaged image, and live file/folder references.'+
        (grouped?' Include one new mixed batch and an independent earlier upload.':'')+
        ' Take two warmups and seven samples per build, including two paint frames at each transition.',
      before:await measure(browser,before,grouped),current:await measure(browser,path.join(__dirname,'branching.html'),grouped)};
    fs.writeFileSync(output,JSON.stringify(report,null,2)+'\n');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
