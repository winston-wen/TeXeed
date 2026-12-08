'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const fs = require('node:fs');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const reference = require('../../tests/performance-baselines/macos-ai-cross-branch-link-20261207/kuma.json');

async function seed(page, source, variant) {
  return page.evaluate(async ({source, variant}) => {
    await document.fonts.ready;
    const parent = current(), id = parent.id;
    state.conversations = state.conversations.filter(c => !c.crossInlineFixture);
    const padding = Array.from({length: 16}, (_, i) => '早先的阅读段落 ' + (i + 1) + '。').join('\n\n');
    parent.draft = '保留父会话未发送草稿';
    parent.turns = [{ id: 'cross-inline-source', question: '跨会话入口', answer: padding + '\n\n' + source.markdown + '\n\n' + padding,
      sentAt: '2026-12-07T00:00:00Z', answeredAt: '2026-12-07T00:00:00Z', incomplete: false }];
    renderConversation();
    const item = [...document.querySelectorAll('#cross-inline-source .passage')].find(el => sourceText(el).includes(source.selection));
    assertForFixture(item != null);
    openBranchFrom({ turn: 'cross-inline-source', block: item.id, quote: source.selection });
    const child = current();
    assertForFixture(child.id !== id);
    child.title = source[variant + 'Title'];
    child.crossInlineFixture = true;
    child.draft = '保留子会话未发送草稿';
    persist();
    openConversation(id);
    return {parent: id, child: child.id, body: item.id, quote: source.selection};
    function assertForFixture(ok) { if (!ok) throw new Error('branch fixture did not load'); }
  }, {source, variant});
}

async function measure(page, source, variant) {
  const ids = await seed(page, source, variant);
  return page.evaluate(async ids => {
    const b = document.querySelector('[data-open-child="' + ids.child + '"]');
    b.scrollIntoView({block: 'center'});
    $('reader').getBoundingClientRect();
    const before = performance.memory?.usedJSHeapSize, start = performance.now();
    b.click();
    $('branch-origin-return')?.getBoundingClientRect();
    const dispatchMs = performance.now() - start;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    const area = $('reader').getBoundingClientRect();
    const controls = [...$('reader').querySelectorAll('button,[role="button"]')].filter(item => {
      const r = item.getBoundingClientRect(); return r.top < area.bottom && r.bottom > area.top && r.width > 0;
    }).length;
    const settledMs = performance.now() - start, childHeap = performance.memory?.usedJSHeapSize;
    const returnStart = performance.now();
    $('branch-origin-return').click();
    $(ids.body).getBoundingClientRect();
    const returnDispatchMs = performance.now() - returnStart;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    return {dispatchMs, settledMs, visibleControls: controls, netHeapBytes: before == null ? null : childHeap - before,
      returnDispatchMs, returnSettledMs: performance.now() - returnStart,
      returnNetHeapBytes: childHeap == null ? null : performance.memory.usedJSHeapSize - childHeap};
  }, ids);
}

async function verify(page, source, variant, width, kind) {
  const ids = await seed(page, source, variant);
  const link = page.getByRole('button', {name: '追问：' + source[variant + 'Title'], exact: true});
  await link.hover();
  const box = await link.boundingBox(), expected = reference[kind+'/'+width][variant].box;
  if (expected[3] < 24) {
    assert(Math.abs(box.height - expected[3]) < .1, `${kind} ${width} ${variant}: ${box.height}, expected ${expected[3]}`);
    assert(Math.abs(box.width - expected[2]) < .05, `${kind} ${width} ${variant}: ${box.width}, expected ${expected[2]}`);
  } else {
    const laneWidth = await link.evaluate(el => {
      const lane = el.closest('td,th,.answer');
      const style = getComputedStyle(lane);
      return lane.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
    });
    assert(box.width <= laneWidth - 6 + .05 && box.width >= expected[2] - .05);
    assert(Math.abs(box.height / 23.4 - Math.round(box.height / 23.4)) < .02 && box.height <= expected[3] + .1);
  }
  assert.equal(await link.evaluate(el => getComputedStyle(el).backgroundColor), 'rgb(75, 66, 66)');
  await page.evaluate(ids => {
    $('composer').setSelectionRange(1, 4);
    const body = $(ids.body).querySelector('.passage-body');
    const tail = sourceTextNodes(body).find(node => node.data.includes('正文'));
    const at = tail.data.lastIndexOf('正文');
    getSelection().setBaseAndExtent(tail, at, tail, at+2);
  }, ids);
  await page.mouse.down();
  assert.equal(await link.evaluate(el => getComputedStyle(el).opacity), '0.7');
  assert.equal(await page.evaluate(() => current().id), ids.parent);
  assert.equal(await link.evaluate(el => document.activeElement === el), true);
  await page.mouse.up();
  await page.locator('#branch-origin-return').waitFor();
  assert.equal(await page.evaluate(() => current().id), ids.child);
  assert.equal(await page.locator('#composer').inputValue(), '保留子会话未发送草稿');
  assert.equal(await page.evaluate(() => document.activeElement.matches('.app')), true);
  await page.locator('#branch-origin-return').click();
  const restored = await page.evaluate(ids => {
    const r = branchQuoteRange({block:ids.body, quote:ids.quote}).getClientRects()[0];
    const clip = $('reader').getBoundingClientRect();
    return { draft:$('composer').value, selected:getSelection().toString(), caret:[$('composer').selectionStart,$('composer').selectionEnd],
      center:r.top-clip.top-clip.height/2, focus:document.activeElement.className, chat:current().id };
  }, ids);
  assert.equal(restored.chat, ids.parent);
  assert.equal(restored.draft, '保留父会话未发送草稿');
  assert.deepEqual(restored.caret, [1,4]);
  assert.equal(restored.selected, '正文');
  assert(Math.abs(restored.center) < 1.25, `source was off center by ${restored.center}`);
  assert.match(restored.focus, /\bapp\b/);
  return {width:box.width,height:box.height,center:restored.center};
}

(async () => {
  const browser = await chromium.launch({headless:true, executablePath:process.env.TEXEED_BROWSER_PATH,
    args:['--enable-precise-memory-info']});
  const target = pathToFileURL(path.join(__dirname,'index.html')).href + '?test=1';
  try {
    const baseline = process.env.TEXEED_CROSS_BRANCH_BASELINE;
    if (baseline) {
      const pages = Object.fromEntries(await Promise.all(['before','candidate'].map(async k =>
        [k, await browser.newPage({viewport:{width:876,height:727}})])));
      await pages.before.goto(pathToFileURL(path.resolve(baseline)).href+'?test=1');
      await pages.candidate.goto(target);
      const pairs=[];
      for (let i=0;i<=7;++i) {
        const pair={};
        for(const k of i%2?['candidate','before']:['before','candidate']){
          pair[k]={};
          for(const kind of ['paragraph','table'])pair[k][kind]=await measure(pages[k],reference.sources[kind],'long');
        }
        if(i)pairs.push(pair);
      }
      if(process.env.TEXEED_CROSS_BRANCH_REPORT)fs.writeFileSync(process.env.TEXEED_CROSS_BRANCH_REPORT,JSON.stringify({pairs},null,2)+'\n');
    } else {
      const geometry={};
      for(const width of [876,450]){
        const page=await browser.newPage({viewport:{width,height:727}});
        const errors=[];page.on('pageerror',e=>errors.push(e.message));
        await page.goto(target);
        for(const kind of ['paragraph','table'])for(const variant of ['medium','long'])
          geometry[`${width}-${kind}-${variant}`]=await verify(page,reference.sources[kind],variant,width,kind);
        assert.deepEqual(errors, []);
        await page.close();
      }
      console.log(JSON.stringify(geometry));
    }
  } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
