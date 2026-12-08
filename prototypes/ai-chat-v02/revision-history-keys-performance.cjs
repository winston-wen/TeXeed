'use strict';

const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const [before, after, output] = process.argv.slice(2);
  const viewport = { width: 1150, height: 900 };
  const browser = await chromium.launch({ headless: true });
  async function measure(entry) {
    const page = await browser.newPage({ viewport });
    try {
      const cdp = await page.context().newCDPSession(page);
      await cdp.send('Performance.enable');
      await page.goto(pathToFileURL(resolve(entry)).href + '?test=1');
      await page.evaluate(async () => {
        await document.fonts.ready;
        current().draft = '保留草稿';
        current().turns = [{ id: 'case', question: '历史窗口', answer: '原答。', segments: [],
          readingRevisions: Array.from({ length: 47 }, (_, i) => ({ id: 'history-' + i, author: '用户',
            at: new Date(Date.UTC(2026, 11, 9, 0, 0, i)).toISOString(),
            rows: [{ id: 'r' + i, level: 0, parts: ['保存版本 ' + i] }] })) }];
        renderConversation();
      });
      await page.locator('#case .turn-footer').click({ button: 'right', position: { x: 3, y: 5 } });
      await page.getByRole('menuitem', { name: '编辑历史', exact: true }).click();
      const history = page.getByRole('dialog', { name: '本轮版本历史' });
      const picker = history.getByRole('combobox');
      const list = history.getByRole('listbox');
      const options = list.getByRole('option');
      await picker.focus();
      await page.keyboard.press('F4');
      await options.nth(24).click();
      await cdp.send('HeapProfiler.collectGarbage');
      const cpu = async () => 1000 * (await cdp.send('Performance.getMetrics')).metrics.find(metric => metric.name === 'TaskDuration').value;
      async function key(name) {
        await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
          includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
        const beforeCpu = await cpu(), start = performance.now();
        await page.keyboard.press(name);
        await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
        const settledMs = performance.now() - start, cpuMs = await cpu() - beforeCpu;
        const { profile } = await cdp.send('HeapProfiler.stopSampling');
        const state = await list.evaluate(node => {
          const clip = node.getBoundingClientRect();
          const visibleRows = [...node.children].filter(row => {
            const box = row.getBoundingClientRect();
            return box.top >= clip.top && box.bottom <= clip.bottom;
          }).length;
          return { visibleRows, scrollY: node.scrollTop, focus: Number(document.activeElement.dataset.version) };
        });
        return { ...state, settledMs, cpuMs, sampledBytes: profile.samples.reduce((total, sample) => total + sample.size, 0) };
      }
      const result = { open: await key('F4'), nextPage: await key('PageDown'), previousPage: await key('PageUp') };
      assert.equal(await picker.getAttribute('data-version'), '23');
      assert.equal(await page.locator('#composer').inputValue(), '保留草稿');
      return result;
    } finally { await page.close(); }
  }
  try {
    const fixtures = { before, after }, pairs = [];
    for (let i = 0; i < 8; i++) {
      const pair = {};
      for (const side of i % 2 ? ['after', 'before'] : ['before', 'after']) pair[side] = await measure(fixtures[side]);
      assert.deepEqual(Object.values(pair.after).map(state => state.focus), [23, 13, 23]);
      if (i) pairs.push(pair);
    }
    writeFileSync(output, JSON.stringify({ chromium: browser.version(), viewport, warmupPairs: 1, pairs }, null, 2) + '\n');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
