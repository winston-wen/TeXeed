'use strict';
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const root = path.resolve(__dirname, '../..');
const baseline = execFileSync('git', ['rev-parse', process.argv[2] || 'a6620d65'], {cwd:root,encoding:'utf8'}).trim();
const output = path.resolve(process.argv[3] || path.join(root,'artifacts','agy-prototype','wizard-browser.json'));
const warm = fs.mkdtempSync(path.join(os.tmpdir(),'texeed-connection-wizard-'));
const relative = 'prototypes/ai-chat-v02';
const hash = file => crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
const median = values => [...values].sort((a,b)=>a-b)[Math.floor(values.length/2)];
const settingsViewport = {width:849,height:700};

async function measure(browser, file, action) {
  const page = await browser.newPage({viewport:settingsViewport,colorScheme:'dark'});
  try {
    const origin = pathToFileURL(file).href + '?test=1';
    await page.goto(origin);
    const session = await page.context().newCDPSession(page);
    await page.evaluate(async action => {
      await document.fonts.ready;
      document.querySelector('#ai-settings').click();
      if (action !== 'wizard') document.querySelector('#connection-new').click();
      await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
    }, action);
    const selector = action === 'wizard' ? '#connection-new' : '[data-type="' + action + '"]';
    if (!await page.locator(selector).count()) return {available:false};
    await session.send('HeapProfiler.collectGarbage');
    const initial = await session.send('Runtime.getHeapUsage');
    const interaction = await page.evaluate(async ({selector,action}) => {
      const control = document.querySelector(selector);
      const target = document.querySelector(action==='wizard' ? '#connection-type-page' : '#connection-editor');
      const start = performance.now();
      control.click();
      target.getBoundingClientRect();
      const immediateMs = performance.now()-start;
      await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
      const settledMs = performance.now()-start;
      const visibleControls = [...target.querySelectorAll('button,input,select')].filter(node=>{
        const {width,height} = node.getBoundingClientRect();
        return width && height && getComputedStyle(node).visibility!=='hidden';
      }).length;
      const focus = document.activeElement;
      return {immediateMs,settledMs,visibleControls,focused:action==='wizard' ? focus.dataset.type==='oauth' : focus.id==='connection-name'};
    }, {selector,action});
    const after = await session.send('Runtime.getHeapUsage');
    return {available:true,...interaction,netHeapBytes:after.usedSize-initial.usedSize};
  } finally { await page.close(); }
}

(async () => {
  try {
    const archive = path.join(warm,'before.tar');
    fs.writeFileSync(archive,execFileSync('git',['archive','--format=tar',baseline,relative],{cwd:root,maxBuffer:100*1024*1024}));
    execFileSync('tar',['-xf',archive,'-C',warm]);
    const files = {baseline:path.join(warm,relative,'index.html'),candidate:path.join(__dirname,'index.html')};
    const browser = await chromium.launch({headless:true,...(process.env.TEXEED_BROWSER_PATH ? {executablePath:process.env.TEXEED_BROWSER_PATH} : {})});
    try {
      const report = {
        baseline, browser:browser.version(), node:process.version,
        host:{platform:os.platform(),release:os.release(),arch:os.arch(),cpu:os.cpus()[0]?.model},
        viewport:settingsViewport,
        sources:Object.fromEntries(Object.entries(files).map(([version,file])=>[version,
          Object.fromEntries([file,path.join(path.dirname(file),'connection-settings.js')].map(name=>[path.basename(name),hash(name)]))])),
        method:'Fresh dark pages with default connection fixture. Timed DOM click, first layout and two animation frames; V8 used-heap delta after a pre-action collection. Alternating order, one warm pair and seven measured pairs. Older prototype has no agy editor.',
        actions:{}
      };
      for (const action of ['wizard','magpie','agy']) {
        const pairs = [];
        for (let index=0; index<=7; index++) {
          const order = index%2 ? ['candidate','baseline'] : ['baseline','candidate'];
          const values = {};
          for (const version of order) values[version] = await measure(browser,files[version],action);
          assert(values.candidate.available && values.candidate.focused);
          assert.equal(values.baseline.available,action!=='agy');
          if (values.baseline.available) assert(values.baseline.focused);
          pairs.push({index,warmup:index===0,order,...values});
        }
        const measured = pairs.slice(1);
        const summary = Object.fromEntries(['immediateMs','settledMs','netHeapBytes','visibleControls'].map(metric=>{
          const candidateMedian = median(measured.map(row=>row.candidate[metric]));
          if (!measured[0].baseline.available) return [metric,{baselineMedian:null,candidateMedian}];
          const diffs = measured.map(row=>row.candidate[metric]-row.baseline[metric]);
          return [metric,{baselineMedian:median(measured.map(row=>row.baseline[metric])),candidateMedian,
            pairedMedian:median(diffs),pairedRange:[Math.min(...diffs),Math.max(...diffs)]}];
        }));
        report.actions[action] = {pairs,summary};
        console.log(action,JSON.stringify(summary));
      }
      fs.mkdirSync(path.dirname(output),{recursive:true});
      fs.writeFileSync(output,JSON.stringify(report,null,2)+'\n');
    } finally { await browser.close(); }
  } finally { fs.rmSync(warm,{recursive:true,force:true}); }
})().catch(error=>{console.error(error);process.exitCode=1;});
