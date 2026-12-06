'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const [reference, output = 'artifacts/composer-items-paired.json'] = process.argv.slice(2);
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
      await page.evaluate(()=>document.fonts.ready);
      return await page.evaluate(async phases=>{
        const by = id=>document.getElementById(id);
        const next = ()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
        const values={};
        for(const [phase,name] of phases){
          const popup=by(name+'-dialog'),anchor=by(name+'-button');
          anchor.focus();
          const heap=performance.memory.usedJSHeapSize,start=performance.now();
          anchor.click();
          const dispatchMs=performance.now()-start;
          await next();
          values[phase]={dispatchMs,settledMs:performance.now()-start,
            heapDelta:performance.memory.usedJSHeapSize-heap,
            controls:[...popup.querySelectorAll('button,input,textarea')].filter(el=>el.getClientRects().length).length,
            width:popup.getBoundingClientRect().width,height:popup.getBoundingClientRect().height};
          by('close-'+name).click();
          await next();
        }
        return values;
      },phases);
    } finally {await page.close();}
  };
  try {
    const pairs=[];
    for(let n=0;n<8;n++){
      const pair={};
      for (const label of (n%2===0?['before','after']:['after','before']))pair[label]=await sample(label==='before'?before:after);
      if(n)pairs.push(pair);
    }
    fs.writeFileSync(output,JSON.stringify({browser:browser.version(),viewport:[900,700],warmupPairs:1,settleFrames:2,pairs},null,2)+'\n');
    console.log('PASS two popup opening pairs');
  } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
