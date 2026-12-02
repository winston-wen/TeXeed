'use strict';
// Replays the historical settings benchmark with the current page's navigation.
const fs = require('node:fs'), path = require('node:path'), cp = require('node:child_process');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const root = path.resolve(__dirname,'../..');
const output = path.join(root,'artifacts','connection-settings-prototype','performance');
fs.mkdirSync(output,{recursive:true});
const before = cp.execFileSync('git',['rev-parse',process.argv[2] || 'HEAD'],{cwd:root,encoding:'utf8'}).trim();
const archive = path.join(output,'before.tar');
fs.writeFileSync(archive,cp.execFileSync('git',['archive','--format=tar',before,'prototypes/ai-chat-v02'],{cwd:root,maxBuffer:100*1024*1024}));
cp.execFileSync('tar',['-xf',archive,'-C',output]);
const versions = {before:path.join(output,'prototypes','ai-chat-v02','index.html'),after:path.join(__dirname,'index.html')};
const median = items => [...items].sort((a,b)=>a-b)[Math.floor(items.length/2)];
(async()=>{
  const browser = await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH ? {executablePath:process.env.TEXEED_BROWSER_PATH} : {})});
  const results = [];
  try {
    for (const operation of ['open','effort','activate','delete-dialog']) {
      for (const [version,file] of Object.entries(versions)) {
        const page = await browser.newPage({viewport:{width:849,height:932},colorScheme:'dark'});
        const cdp = await page.context().newCDPSession(page);
        async function sample(work) {
          await page.goto(pathToFileURL(file).href+'?test=1');
          await page.evaluate(async ({operation,version})=>{
            await document.fonts.ready;
            if (operation !== 'open') document.querySelector('#ai-settings').click();
            if (operation === 'effort' && version === 'after') document.querySelector('[data-id="personal"][data-action="edit"]').click();
            await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
          },{operation,version});
          await cdp.send('HeapProfiler.startSampling',{samplingInterval:1024,includeObjectsCollectedByMajorGC:true,includeObjectsCollectedByMinorGC:true});
          const timing = await page.evaluate(async ({operation,version,work})=>{
            const start=performance.now();
            if (work) {
              if (operation === 'open') document.querySelector('#ai-settings').click();
              if (operation === 'effort') {
                const select = document.querySelector('#settings-effort');select.value='低';select.dispatchEvent(new Event('change'));
                if (version === 'after') document.querySelector('#connection-editor [type=submit]').click();
              }
              if (operation === 'activate' && version === 'after') document.querySelector('[data-id="team"][data-action="enable"]').click();
              if (operation === 'activate' && version === 'before') {
                const select=document.querySelector('#settings-account');select.value='team';select.dispatchEvent(new Event('change'));
              }
              if (operation === 'delete-dialog') document.querySelector(version==='after' ? '[data-id="personal"][data-action="remove"]' : '#settings-delete-workspace').click();
            }
            const sync=performance.now()-start;
            await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
            await new Promise(done=>setTimeout(done,operation === 'activate' ? 1800 : 220));
            return {sync,elapsed:performance.now()-start};
          },{operation,version,work});
          const {profile} = await cdp.send('HeapProfiler.stopSampling');
          return {...timing,bytes:profile.samples.reduce((sum,sample)=>sum+sample.size,0)};
        }
        const pairs=[];
        for (let i=-2; i<7; i++) {
          await page.evaluate(()=>localStorage.clear()).catch(()=>{});
          const empty=await sample(false),tested=await sample(true);
          if (i>=0) pairs.push({empty,tested});
        }
        const controls=await page.evaluate(()=>Array.from(document.querySelectorAll('button,input,select,textarea')).filter(el=>{
          const r=el.getBoundingClientRect();return r.width>0 && r.height>0 && r.bottom>0 && r.top<innerHeight && getComputedStyle(el).visibility!=='hidden';
        }).length);
        const result={operation,version,controls,syncMs:median(pairs.map(p=>p.tested.sync)),elapsedMs:median(pairs.map(p=>p.tested.elapsed-p.empty.elapsed)),allocatedBytes:median(pairs.map(p=>p.tested.bytes-p.empty.bytes)),pairs};
        results.push(result); console.log(JSON.stringify({...result,pairs:undefined})); await page.close();
      }
    }
    fs.writeFileSync(path.join(output,'comparison.json'),JSON.stringify({before,browser:browser.version(),viewport:'849x932',results},null,2));
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
