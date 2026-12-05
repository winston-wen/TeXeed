'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const before = process.argv[2];
const after = process.argv[3];
const count = Number(process.argv[4] || '7');
const directory = process.argv.includes('--directory');
const fixture = directory ? require('../../performance-fixtures/ai-attachment-drop/external-directory.json')
  : require('../../performance-fixtures/ai-attachment-drop/paths.json');
assert.ok(before && after && Number.isInteger(count) && count > 0);

function median(values) {
  const sorted = values.toSorted((a, b) => a - b);
  const i = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[i] : (sorted[i - 1] + sorted[i]) / 2;
}

async function sample(browser, folder) {
  const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
  try {
    await page.goto(pathToFileURL(path.resolve(folder, 'branching.html')).href);
    await page.evaluate(() => branchDemo.reset());
    await page.locator('#composer').fill(fixture.draft);
    return await page.evaluate(({ fixture, directory }) => new Promise(resolve => {
      const composer = document.getElementById('composer');
      const button = document.getElementById('attachments-toggle');
      const heap = () => performance.memory?.usedJSHeapSize ?? 0;
      const transfer = new DataTransfer();
      if (directory) {
        const name = fixture.folder.split('/').at(-1);
        transfer.items.add(new File([], name));
        Object.defineProperty(transfer, 'items', { value: [
          { kind: 'file', webkitGetAsEntry: () => ({ name, isDirectory: true }) }
        ] });
      } else {
        transfer.items.add(new File([fixture.originalOutsideText], 'notes.txt', { type: 'text/plain' }));
      }
      const event = new DragEvent('drop', { dataTransfer: transfer, shiftKey: true, bubbles: true, cancelable: true });
      const startHeap = heap();
      const start = performance.now();
      let dispatchMilliseconds;
      const ready = () => {
        if (button.textContent !== '附件 · 1') return;
        observer.disconnect();
        const pendingMilliseconds = performance.now() - start;
        requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(() => {
          const settledMilliseconds = performance.now() - start;
          const controls = [...document.querySelectorAll('button,textarea,select,input')].filter(node => node.getClientRects().length).length;
          const heapDelta = heap() - startHeap;
          const state = branchDemo.getState();
          const [attachment] = state.sessions.find(session => session.id === state.active).attachments;
          resolve({ dispatchMilliseconds, pendingMilliseconds, settledMilliseconds, controls, heapDelta,
            kind: attachment.referenceKind ?? 'upload', data: attachment.data ?? '', path: attachment.path,
            status: document.getElementById('status').textContent, draft: composer.value });
        }, 60)));
      };
      const observer = new MutationObserver(ready);
      observer.observe(button, { childList: true });
      composer.dispatchEvent(event);
      dispatchMilliseconds = performance.now() - start;
      ready();
    }), { fixture, directory });
  } finally { await page.close(); }
}

(async () => {
  const browser = await chromium.launch({ headless: true, args: ['--enable-precise-memory-info'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const pairs = [];
    for (let index = 0; index <= count; index++) {
      const versions = [['before', before], ['candidate', after]];
      if (index % 2) versions.reverse();
      const pair = {};
      for (const [key, folder] of versions) pair[key] = await sample(browser, folder);
      if (directory) {
        for (const sample of Object.values(pair)) {
          assert.equal(sample.kind, 'directory');
          assert.equal(sample.path, fixture.folder.split('/').at(-1) + '/');
          assert.equal(sample.data, '');
        }
        assert.match(pair.candidate.status, /原型无法重新读取本机文件夹/);
      } else {
        assert.equal(pair.before.kind, 'file');
        assert.equal(pair.candidate.kind, 'upload');
        assert.equal(Buffer.from(pair.candidate.data.split(',')[1], 'base64').toString(), fixture.originalOutsideText);
      }
      assert.equal(pair.candidate.draft, fixture.draft);
      if (index) pairs.push(pair);
    }
    const keys = ['dispatchMilliseconds', 'pendingMilliseconds', 'settledMilliseconds', 'controls', 'heapDelta'];
    const pairedMedians = Object.fromEntries(keys.map(key => [key, median(pairs.map(pair => pair.candidate[key] - pair.before[key]))]));
    console.log(JSON.stringify({ chromium: browser.version(), viewport: [1000, 800], pairs, pairedMedians }, null, 2));
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
