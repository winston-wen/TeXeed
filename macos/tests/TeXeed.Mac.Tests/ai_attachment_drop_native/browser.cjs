'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const before = process.argv[2];
const after = process.argv[3];
const count = Number(process.argv[4] || '7');
const directory = process.argv.includes('--directory');
const mixed = process.argv.includes('--mixed-invalid');
const fixture = mixed ? require('../../performance-fixtures/ai-attachment-drop/invalid-files.json')
  : directory ? require('../../performance-fixtures/ai-attachment-drop/external-directory.json')
  : require('../../performance-fixtures/ai-attachment-drop/paths.json');
assert.ok(before && after && Number.isInteger(count) && count > 0);

function median(values) {
  const sorted = values.toSorted((a, b) => a - b);
  const i = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[i] : (sorted[i - 1] + sorted[i]) / 2;
}

async function sample(browser, folder, candidate, reverse) {
  const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
  try {
    await page.goto(pathToFileURL(path.resolve(folder, 'branching.html')).href);
    await page.evaluate(() => branchDemo.reset());
    await page.locator('#composer').fill(fixture.draft);
    return await page.evaluate(({ fixture, directory, mixed, candidate, reverse }) => new Promise(resolve => {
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
      } else if (mixed) {
        const files = [new File([fixture.validText], fixture.validName, { type: 'text/plain' }),
          new File([], fixture.emptyName, { type: 'text/plain' })];
        if (reverse) files.reverse();
        for (const file of files) transfer.items.add(file);
      } else {
        transfer.items.add(new File([fixture.originalOutsideText], 'notes.txt', { type: 'text/plain' }));
      }
      const event = new DragEvent('drop', { dataTransfer: transfer, shiftKey: true, bubbles: true, cancelable: true });
      const startHeap = heap();
      const start = performance.now();
      let dispatchMilliseconds;
      const ready = () => {
        if (button.textContent !== (mixed && !candidate ? '附件 · 2' : '附件 · 1')) return;
        observer.disconnect();
        const pendingMilliseconds = performance.now() - start;
        requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(() => {
          const settledMilliseconds = performance.now() - start;
          const controls = [...document.querySelectorAll('button,textarea,select,input')].filter(node => node.getClientRects().length).length;
          const heapDelta = heap() - startHeap;
          const state = branchDemo.getState();
          const attachments = state.sessions.find(session => session.id === state.active).attachments;
          const attachment = mixed ? attachments.find(item => item.name === fixture.validName) : attachments[0];
          resolve({ dispatchMilliseconds, pendingMilliseconds, settledMilliseconds, controls, heapDelta,
            kind: attachment.referenceKind ?? 'upload', data: attachment.data ?? '', path: attachment.path,
            names: attachments.map(item => item.name),
            status: document.getElementById('status').textContent, draft: composer.value });
        }, 60)));
      };
      const observer = new MutationObserver(ready);
      observer.observe(button, { childList: true });
      composer.dispatchEvent(event);
      dispatchMilliseconds = performance.now() - start;
      ready();
    }), { fixture, directory, mixed, candidate, reverse });
  } finally { await page.close(); }
}

async function mixedRoutes(browser) {
  const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
  try {
    await page.goto(pathToFileURL(path.resolve(after, 'branching.html')).href);
    await page.evaluate(() => branchDemo.reset());
    const composer = page.locator('#composer');
    await composer.fill(fixture.draft);
    await composer.evaluate(node => node.setSelectionRange(2, 6));
    const files = [
      { name: fixture.emptyName, mimeType: 'text/plain', buffer: Buffer.alloc(0) },
      { name: fixture.validName, mimeType: 'text/plain', buffer: Buffer.from(fixture.validText) },
    ];
    await page.locator('#file-input').setInputFiles(files);
    await page.waitForFunction(name => document.querySelector('#status').textContent.includes('已跳过空文件 ' + name),
      fixture.emptyName);
    await composer.evaluate((node, { emptyName, validName, validText }) => {
      const data = new DataTransfer();
      data.items.add(new File([validText], validName, { type: 'text/plain' }));
      data.items.add(new File([], emptyName, { type: 'text/plain' }));
      node.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
    }, fixture);
    await page.waitForFunction(() => document.querySelector('#attachments-toggle').textContent === '附件 · 2');
    assert.deepEqual(await composer.evaluate(node => [node.value, node.selectionStart, node.selectionEnd]), [fixture.draft, 2, 6]);
    await page.locator('#file-input').setInputFiles(files.slice(0, 1));
    await page.waitForFunction(() => document.querySelector('#status').textContent.includes('没有可添加的文件或文件夹'));
    await page.reload();
    const persisted = await page.evaluate(() => {
      const book = branchDemo.getState();
      const session = book.sessions.find(item => item.id === book.active);
      return { draft: session.draft, names: session.attachments.map(item => item.name) };
    });
    assert.deepEqual(persisted, { draft: fixture.draft, names: [fixture.validName, fixture.validName] });
    return { independentRoutes: ['upload', 'paste', 'all-invalid', 'reload'], draftAndSelectionPreserved: true };
  } finally { await page.close(); }
}

(async () => {
  const browser = await chromium.launch({ headless: true, args: ['--enable-precise-memory-info'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    if (mixed && process.argv.includes('--functional-only')) {
      console.log(JSON.stringify(await mixedRoutes(browser)));
      return;
    }
    const pairs = [];
    for (let index = 0; index <= count; index++) {
      const versions = [['before', before], ['candidate', after]];
      if (index % 2) versions.reverse();
      const pair = {};
      for (const [key, folder] of versions) pair[key] = await sample(browser, folder, key === 'candidate', Boolean(index % 2));
      if (mixed) {
        const original = [fixture.validName, fixture.emptyName];
        if (index % 2) original.reverse();
        assert.deepEqual(pair.before.names, original);
        assert.deepEqual(pair.candidate.names, [fixture.validName]);
        assert.match(pair.candidate.status, /已跳过空文件/);
        assert.equal(Buffer.from(pair.candidate.data.split(',')[1], 'base64').toString(), fixture.validText);
      } else if (directory) {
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
    const functional = mixed ? await mixedRoutes(browser) : undefined;
    console.log(JSON.stringify({ chromium: browser.version(), viewport: [1000, 800], pairs, pairedMedians, functional }, null, 2));
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
