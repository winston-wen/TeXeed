'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = fs.readFileSync(path.resolve(__dirname,
  '../../tests/TeXeed.Mac.Tests/ai_paragraph_gaps_native/fixture.md'), 'utf8').trimEnd();
const tags = ['普通甲','普通乙','正文丙','核对','紧列甲','紧列乙','紧列丙','正文丁',
  '空行甲','空行乙','空行丙','空行丁','松列甲','松列乙','松列丙','正文戊'];

async function seed(page, source) {
  return page.evaluate(async source => {
    await document.fonts.ready;
    const c = current();
    c.draft = '保留这些草稿。';
    c.turns = [{ id: 'para-gap', question: '段间距对照', answer: source, segments: [],
      answeredAt: '2026-12-07T00:00:00Z' }];
    $('composer').value = c.draft;
    const start = performance.now();
    renderTurns();
    const answer = document.querySelector('#para-gap .answer');
    answer.getBoundingClientRect();
    return { dispatchMs: performance.now() - start };
  }, source);
}

async function geometry(page) {
  return page.evaluate(tags => {
    const reader = $('reader'), root = document.querySelector('#para-gap .answer');
    const answerBlocks = [...root.querySelectorAll('p,li')].filter(n => !n.querySelector('p,li'));
    const probe = document.createElement('span');
    probe.style.cssText = 'display:inline-block;width:0;height:0;line-height:0;vertical-align:baseline';
    const result = {};
    for (const label of tags) {
      const paragraph = answerBlocks.find(n => n.textContent.trim().startsWith(label));
      if (!paragraph) throw Error('Missing ' + label);
      paragraph.prepend(probe);
      const first = probe.getBoundingClientRect().top;
      paragraph.append(probe);
      const last = probe.getBoundingClientRect().top;
      probe.remove();
      result[label] = { first, last, lineHeight: parseFloat(getComputedStyle(paragraph).lineHeight) };
    }
    return { lines: result, width: reader.clientWidth, draft: $('composer').value,
      untouched: current().turns[0].answer,
      controls: [...reader.querySelectorAll('button,[role=button],a')].filter(n => {
        const b = n.getBoundingClientRect(), r = reader.getBoundingClientRect();
        return b.width && b.height && b.bottom > r.top && b.top < r.bottom;
      }).length };
  }, tags);
}

function verify({ lines, draft, untouched }) {
  assert.equal(draft,'保留这些草稿。');
  assert.equal(untouched,fixture);
  const pitch = (a,b) => lines[b].first - lines[a].last;
  const eq = (value, expected, label) => assert(Math.abs(value-expected)<0.25, label + ': ' + value);
  for (const [a,b] of [
    ['普通甲','普通乙'],['普通乙','正文丙'],['正文丙','核对'],['紧列丙','正文丁'],
    ['正文丁','空行甲'],['空行甲','空行乙'],['空行乙','空行丙'],['空行丙','空行丁'],
    ['空行丁','松列甲'],['松列丙','正文戊']
  ]) eq(pitch(a,b),38.125,a+' → '+b);
  for (const [a,b] of [['紧列乙','紧列丙'],['松列甲','松列乙'],['松列乙','松列丙']]) eq(pitch(a,b),28.125,a+' → '+b);
  for (const [a,g] of Object.entries(lines)) eq(g.lineHeight,28.125,a+' line height');
  const before = pitch('核对','紧列甲'), after = pitch('紧列甲','紧列乙');
  assert(before > 30 && before < 41 && after > 24 && after < 38, 'mixed-line paragraph gap '+before+'/'+after);
}

(async () => {
  const browser = await chromium.launch({ headless:true, executablePath:process.env.TEXEED_BROWSER_PATH,
    args:['--enable-precise-memory-info'] });
  const URL = pathToFileURL(path.join(__dirname,'index.html')).href+'?test=1';
  try {
    const baseline = process.env.TEXEED_GAP_BASELINE;
    if (!baseline) {
      const page = await browser.newPage({viewport:{width:876,height:727}});
      const errors = [];
      page.on('pageerror',e=>errors.push(e.message));
      await page.goto(URL);
      for (const theme of ['dark','light']) {
        await page.evaluate(theme=>document.documentElement.dataset.theme=theme,theme);
        await seed(page,fixture);
        for (const width of [876,520,876]) {
          await page.setViewportSize({width,height:727});
          verify(await geometry(page));
        }
      }
      assert.deepEqual(errors,[]);
      console.log('PASS normal/list/inline-TeX spacing, tight and loose lists, multiple blank lines, two themes and widths');
    } else {
      const pages = {before:await browser.newPage({viewport:{width:876,height:727}}),
        candidate:await browser.newPage({viewport:{width:876,height:727}})};
      await pages.before.goto(pathToFileURL(path.resolve(baseline)).href+'?test=1');
      await pages.candidate.goto(URL);
      const profilers = new Map();
      if(process.env.TEXEED_GAP_COLLECT_GARBAGE==='1')
        for(const page of Object.values(pages))profilers.set(page,await page.context().newCDPSession(page));
      const measure = async (page,source) => {
        await page.setViewportSize({width:876,height:727});
        await profilers.get(page)?.send('HeapProfiler.collectGarbage');
        const heap0=await page.evaluate(()=>performance.memory.usedJSHeapSize);
        const {dispatchMs}=await seed(page,source);
        const start=performance.now();
        await page.setViewportSize({width:520,height:727});
        await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
        const settledMs=performance.now()-start;
        await profilers.get(page)?.send('HeapProfiler.collectGarbage');
        const heapBytes=await page.evaluate(()=>performance.memory.usedJSHeapSize)-heap0;
        return {dispatchMs,settledMs,heapBytes,controls:(await geometry(page)).controls};
      };
      const trials=[];
      const long=fixture+'\n\n'+Array.from({length:180},(_,i)=>'延伸段落 '+i+'：检查普通正文。').join('\n\n');
      for(let i=0;i<=7;i++){
        const pair={};
        for(const label of (i%2?['candidate','before']:['before','candidate']))
          pair[label]={short:await measure(pages[label],fixture),long:await measure(pages[label],long)};
        if(i)trials.push(pair);
      }
      fs.writeFileSync(process.env.TEXEED_GAP_REPORT,JSON.stringify({pairs:trials},null,2)+'\n');
    }
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
