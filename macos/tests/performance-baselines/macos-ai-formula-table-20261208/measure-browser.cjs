'use strict';
const fs = require('node:fs');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const {execFileSync} = require('node:child_process');

const project = path.resolve(__dirname, '../../..');
const prototype = 'prototypes/ai-chat-v02';
const baseline = 'e8572eb8';
const fixture = fs.readFileSync(path.join(project, 'tests/TeXeed.Mac.Tests/ai_formula_table_native/fixture.md'), 'utf8').trim();
const output = path.resolve(process.argv[2] || 'artifacts/ai-formula-table-browser');
fs.mkdirSync(output, {recursive:true});
const before = fs.mkdtempSync(path.join(output, 'before-'));
fs.writeFileSync(path.join(before, 'snapshot.tar'),
  execFileSync('git', ['archive', baseline, prototype], {cwd:project, maxBuffer:64*1024*1024}));
execFileSync('tar', ['xf', 'snapshot.tar'], {cwd:before});
fs.unlinkSync(path.join(before, 'snapshot.tar'));

function sampledBytes(node) {
  return node.selfSize + node.children.reduce((bytes, child) => bytes + sampledBytes(child), 0);
}

(async () => {
  const browser = await chromium.launch({headless:true});
  try {
    const versions = {before, candidate:project};
    const pages = {};
    for (const [name, root] of Object.entries(versions)) {
      const page = await browser.newPage({viewport:{width:880,height:720}});
      await page.goto(pathToFileURL(path.join(root, prototype, 'index.html')).href + '?test=1');
      await page.evaluate(() => document.fonts.ready);
      pages[name] = [page, await page.context().newCDPSession(page)];
    }
    async function trial(name) {
      const [page, devtools] = pages[name];
      await page.setViewportSize({width:880,height:720});
      await devtools.send('HeapProfiler.startSampling', {samplingInterval:1024, includeObjectsCollectedByMajorGC:true,
        includeObjectsCollectedByMinorGC:true});
      const render = await page.evaluate(async answer => {
        const start = performance.now();
        current().turns = [{id:'table-fixture', question:'核对系数数组', answer, segments:[]}];
        renderConversation();
        const table = document.querySelector('#table-fixture .table-wrap');
        const width = table.scrollWidth;
        const synchronous = performance.now()-start;
        await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
        return {width, synchronous, settled:performance.now()-start};
      }, fixture);
      await page.setViewportSize({width:480,height:720});
      const narrow = await page.evaluate(async () => {
        const start = performance.now(), table = document.querySelector('#table-fixture .table-wrap');
        table.scrollLeft = table.scrollWidth;
        const right = table.getBoundingClientRect().right;
        const clip = table.scrollLeft;
        await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
        const controls = [...document.querySelectorAll('button,input,select,textarea,[role=button]')].filter(el => {
          const r = el.getBoundingClientRect();
          return r.width > 0 && r.height > 0 && r.top < innerHeight && r.left < innerWidth &&
            r.bottom > 0 && r.right > 0 && getComputedStyle(el).visibility !== 'hidden';
        }).length;
        return {settled:performance.now()-start, clip, right, controls};
      });
      const {profile} = await devtools.send('HeapProfiler.stopSampling');
      return {render, narrow, sampledBytes:sampledBytes(profile.head)};
    }
    const pairs = [];
    for (let index = 0; index < 8; index++) {
      const order = index%2 ? ['candidate','before'] : ['before','candidate'];
      const pair = {};
      for (const name of order) pair[name] = await trial(name);
      if (index) pairs.push(pair);
    }
    fs.writeFileSync(path.join(output,'browser-paired.json'), JSON.stringify({baseline, browser:browser.version(),pairs}, null, 2)+'\n');
    console.log('PASS', pairs.length, 'paired browser measurements');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
