'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/performance-fixtures/ai-upstream-return.json');

async function seed(page) {
  await page.evaluate(fixture => {
    const makeParagraphs = (text, start) => Array.from({length: fixture.paragraphsPerSide},
      (_, i) => text.replace('{index}', start + i));
    const before = makeParagraphs(fixture.before, 1);
    const after = makeParagraphs(fixture.after, before.length + 1);
    const answer = [...before, fixture.quote, ...after].join('\n\n');
    state.conversations = [
      {id: 'root', title: '父会话 ROOT', draft: fixture.rootDraft, entries: [],
        turns: [{id: 'origin', question: '来源问题', answer}]},
      {id: 'child', title: '子会话 CHILD', draft: fixture.childDraft, entries: [], turns: [],
        branchSource: {parentId: 'root', turn: 'origin', block: 'origin-p16', endBlock: 'origin-p16',
          endTextOffset: fixture.quote.length, quote: fixture.quote}},
    ];
    openConversation('child');
  }, fixture);
}

async function run(page) {
  await seed(page);
  const upstream = page.locator('#branch-upstream');
  const source = page.locator('#origin-p16 .passage-body');
  async function goUp(selection) {
    await page.evaluate(() => status('正在读取会话…'));
    assert.ok(await page.locator('#status').isVisible());
    await upstream.click();
    const info = await source.evaluate(async (paragraph, quote) => {
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      const range = branchQuoteRange({block: paragraph.closest('.passage').id, quote});
      const box = range.getClientRects()[0];
      const viewport = document.getElementById('reader');
      const frame = viewport.getBoundingClientRect();
      return {offsetFromCenter: box.top - frame.top - viewport.clientHeight / 2,
        viewportHeight: viewport.clientHeight, noticeHidden: document.getElementById('status').hidden,
        focus: document.activeElement.matches('.app'), selection: getSelection().toString()};
    }, fixture.quote);
    assert.ok(Math.abs(info.offsetFromCenter) < 1 && info.viewportHeight > 0, JSON.stringify(info));
    assert.ok(info.noticeHidden && info.focus, JSON.stringify(info));
    assert.equal(info.selection, selection);
    assert.equal(await page.locator('#composer').inputValue(), fixture.rootDraft);
    return info;
  }
  const cold = await goUp('');
  const selection = 'Reference paragraph 18.';
  await page.evaluate(text => {
    const paragraph = Array.from(document.querySelectorAll('#origin .passage-body')).find(el => el.textContent.startsWith(text));
    const range = document.createRange();
    range.setStart(paragraph.querySelector('p').firstChild, 0);
    range.setEnd(paragraph.querySelector('p').firstChild, text.length);
    getSelection().removeAllRanges();
    getSelection().addRange(range);
  }, selection);
  await source.locator('[data-open-child="child"]').click();
  assert.equal(await page.locator('#composer').inputValue(), fixture.childDraft);
  return {cold, warm: await goUp(selection)};
}

async function measure(browser, baselineEntry) {
  const variants = {};
  for (const [label, entry] of Object.entries({before: baselineEntry, after: path.join(__dirname, 'index.html')})) {
    const page = await open(browser, entry);
    const cdp = await page.context().newCDPSession(page);
    await cdp.send('Performance.enable');
    variants[label] = {page, cdp};
  }
  const pairs = [];
  for (let index = 0; index < 9; index++) {
    const pair = {};
    const order = Object.keys(variants);
    if (index % 2) order.reverse();
    for (const label of order) {
      const {page, cdp} = variants[label];
      await seed(page);
      await page.evaluate(() => status('正在读取会话…'));
      await cdp.send('HeapProfiler.collectGarbage');
      await cdp.send('HeapProfiler.startSampling', {samplingInterval: 4096,
        includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true});
      const cpu = async () => 1000 * (await cdp.send('Performance.getMetrics')).metrics.find(item => item.name === 'TaskDuration').value;
      const started = await cpu();
      const sample = await page.evaluate(async ({quote, rootDraft}) => {
        const reader = $('reader');
        const began = performance.now();
        $('branch-upstream').click();
        const dispatchMs = performance.now() - began;
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        const settledMs = performance.now() - began;
        const rect = branchQuoteRange({block: 'origin-p16', quote}).getClientRects()[0];
        const viewport = reader.getBoundingClientRect();
        const visibleControls = Array.from(document.querySelectorAll('.app button, .app [role=button]')).filter(control => {
          const box = control.getBoundingClientRect();
          const clip = reader.contains(control) ? viewport : document.documentElement.getBoundingClientRect();
          return box.width && box.height && box.top < clip.bottom && box.bottom > clip.top;
        }).length;
        return {dispatchMs, settledMs, visibleControls,
          offset: rect.top - viewport.top - reader.clientHeight / 2,
          ready: $('status').hidden && $('composer').value === rootDraft};
      }, fixture);
      assert.ok(sample.ready && Math.abs(sample.offset) < 1, JSON.stringify(sample));
      const cpuMs = await cpu() - started;
      const {profile} = await cdp.send('HeapProfiler.stopSampling');
      pair[label] = {...sample, cpuMs, sampledBytes: profile.samples.reduce((bytes, stack) => bytes + stack.size, 0)};
    }
    if (index >= 2) pairs.push(pair);
  }
  return {chromium: browser.version(), pairs};
}

async function open(browser, entry) {
  const page = await browser.newPage({viewport: {width: 479, height: 795}});
  await page.goto(pathToFileURL(path.resolve(entry)).href + '?test=1');
  await page.evaluate(() => document.fonts.ready);
  return page;
}

(async () => {
  const browser = await chromium.launch({executablePath: process.env.TEXEED_BROWSER_PATH});
  try {
    const entry = process.env.TEXEED_ORIGIN_PROTO || path.join(__dirname, 'index.html');
    const result = process.env.TEXEED_UPSTREAM_BASELINE
      ? await measure(browser, process.env.TEXEED_UPSTREAM_BASELINE)
      : await run(await open(browser, entry));
    if (process.env.TEXEED_UPSTREAM_EVIDENCE) {
      fs.writeFileSync(process.env.TEXEED_UPSTREAM_EVIDENCE, JSON.stringify(result, null, 2) + '\n');
    }
    console.log(JSON.stringify(result));
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
