'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const [before, output, count='7'] = process.argv.slice(2);
const fixtures = { before, after:path.join(__dirname,'index.html') };
const median = values => values.sort((a,b)=>a-b)[Math.floor(values.length/2)];

(async()=>{
  const browser = await chromium.launch({
    headless:true,args:['--enable-precise-memory-info'],
    ...(process.env.TEXEED_BROWSER_PATH?{executablePath:process.env.TEXEED_BROWSER_PATH}:{})
  });
  try {
    const measure=async file=>{
      const page=await browser.newPage({viewport:{width:700,height:544},deviceScaleFactor:2});
      try {
        await page.goto(pathToFileURL(file).href+'?preview=visual&test=1');
        await page.evaluate(()=>document.fonts.ready);
        if(process.env.TEXEED_WARM_OPTIONS){
          await page.evaluate(()=>document.querySelector('#options-button').click());
          await page.keyboard.press('Escape');
        }
        const opened=await page.evaluate(async()=>{
          const menu=document.querySelector('#options');
          const heap=performance.memory.usedJSHeapSize, start=performance.now();
          document.querySelector('#options-button').click();
          const synchronous=performance.now()-start;
          await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
          if(menu.hidden||!menu.getClientRects().length)throw Error('Could not open plus');
          return {syncMs:synchronous,settledMs:performance.now()-start,bytes:performance.memory.usedJSHeapSize-heap,
            controls:[...menu.querySelectorAll('button')].filter(b=>b.getClientRects().length).length};
        });
        await page.keyboard.press('Escape');
        const dismissed=await page.evaluate(async()=>{
          await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
          return document.querySelector('#options').hidden;
        });
        if(!dismissed)throw Error('Could not dismiss plus');
        return opened;
      } finally { await page.close(); }
    };
    const pairs=[];
    for(let i=0;i<=Number(count);i++){
      const pair={};
      for(const key of i%2?['after','before']:['before','after'])pair[key]=await measure(fixtures[key]);
      if(i)pairs.push(pair);
    }
    const stats=Object.fromEntries(Object.keys(pairs[0].before).map(metric=>[metric,{
      before:median(pairs.map(p=>p.before[metric])),after:median(pairs.map(p=>p.after[metric])),
      delta:median(pairs.map(p=>p.after[metric]-p.before[metric]))
    }]));
    fs.writeFileSync(output,JSON.stringify({browser:browser.version(),viewport:[700,544],warmupPairs:1,
      warmMenu:Boolean(process.env.TEXEED_WARM_OPTIONS),
      settleAnimationFrames:2,stats,pairs},null,2)+'\n');
    console.log(stats);
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
