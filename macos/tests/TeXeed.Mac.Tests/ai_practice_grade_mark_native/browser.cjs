'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const before = process.argv[2];
const candidate = process.argv[3] || path.resolve(__dirname, '../../../prototypes/ai-chat-v02');
const pairCount = Number(process.argv[4] || '7');
assert.ok(before && Number.isInteger(pairCount) && pairCount > 0);
const median = values => {
  const sorted = values.toSorted((a, b) => a - b);
  const i = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[i] : (sorted[i - 1] + sorted[i]) / 2;
};

async function sample(browser, folder) {
  const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
  try {
    await page.goto(pathToFileURL(path.resolve(folder, 'branching.html')).href);
    await page.evaluate(() => branchDemo.reset());
    await page.locator('#demo-forms').click();
    await page.getByLabel('A 的 a').fill('83');
    await page.getByLabel('A 的 b').fill('99');
    return await page.evaluate(async () => {
      const field = () => document.querySelector('input[aria-label="A 的 b"]');
      const rowHeight = () => field().closest('tr').getBoundingClientRect().height;
      const heapSize = () => performance.memory?.usedJSHeapSize ?? 0;
      const ungradedHeight = rowHeight();
      const state = branchDemo.getState();
      const session = state.sessions.find(item => item.id === state.active);
      const prompt = session.turns.find(turn => turn.answer.some(part => part.kind === 'exercise'));
      session.turns.push({ id: 'graded-performance-fixture', question: '请批改我的答案', answer: [],
        formAssessment: { id: 'grade-performance', turnId: prompt.id, fields: {
          Aa: { value: '83', correct: true }, Ab: { value: '99', correct: false, comment: '请重新计算' }
        } }
      });
      const previousHeap = heapSize();
      const started = performance.now();
      branchDemo.setState(state);
      rowHeight();
      const dispatchMS = performance.now() - started;
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      await new Promise(resolve => setTimeout(resolve, 60));
      const settledMS = performance.now() - started;
      const fieldRow = field().closest('tr');
      const marks = [...fieldRow.querySelectorAll('.exercise-verdict')].filter(mark => mark.getClientRects().length);
      const visibleControls = [...field().closest('.exercise').querySelectorAll('input, textarea, button, .exercise-verdict')]
        .filter(control => control.getClientRects().length).length;
      return { dispatchMS, settledMS, liveBytesChanged: heapSize() - previousHeap, visibleControls,
        ungradedHeight, gradedHeight: rowHeight(), mark: marks.at(-1)?.textContent, tooltip: marks.at(-1)?.title };
    });
  } finally {
    await page.close();
  }
}

(async () => {
  const browser = await chromium.launch({ headless: true, args: ['--enable-precise-memory-info'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const pairs = [];
    for (let index = 0; index <= pairCount; index++) {
      const order = [['before', before], ['candidate', candidate]];
      if (index % 2) order.reverse();
      const pair = {};
      for (const [key, folder] of order) pair[key] = await sample(browser, folder);
      assert.equal(pair.candidate.mark, '✕');
      assert.equal(pair.candidate.tooltip, 'AI 判定：错误\n请重新计算');
      assert.equal(pair.candidate.ungradedHeight, pair.candidate.gradedHeight);
      if (index) pairs.push(pair);
    }
    const keys = ['dispatchMS', 'settledMS', 'liveBytesChanged', 'visibleControls'];
    const difference = Object.fromEntries(keys.map(key => [key, median(pairs.map(pair => pair.candidate[key] - pair.before[key]))]));
    console.log(JSON.stringify({ browser: browser.version(), viewport: [1000, 800], pairs, pairedMedianChange: difference }, null, 2));
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
