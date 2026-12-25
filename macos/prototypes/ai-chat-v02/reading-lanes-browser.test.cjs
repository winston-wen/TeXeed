'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/TeXeed.Mac.Tests/ai_footer_context_native/fixture.json');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 620, height: 850 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(({ turns }) => {
      const host = current();
      host.draft = '保留原稿';
      host.turns = turns.map(({ id, prompt, answer, sentReference }) => ({
        id, question: prompt, prompt, answer, segments: [],
        annotations: sentReference ? [{ id: sentReference.id, title: 'AI 回答批注',
          question: sentReference.question, quote: sentReference.quote, sources: [], pdf: [] }] : []
      }));
      host.turns[0].answer = '正文起点。\n\n| 很长的左侧列标题 | 很长的中间列标题 | 很长的右侧列标题 |\n' +
        '| --- | --- | --- |\n| 第一项详细材料 | 第二项详细材料 | 第三项详细材料 |';
      host.turns.push({ ...host.turns[1], id: 'citation-only', question: '', prompt: '' },
        { id: 'folded', question: '折叠轮提问', answer: '折叠轮正文。', segments: [], collapsed: true });
      renderConversation();
    }, fixture);

    for (const width of [780, 620, 430, 780]) {
      await page.setViewportSize({ width, height: 850 });
      await page.locator('#folded .fold-line').scrollIntoViewIfNeeded();
      const actual = await page.evaluate(() => {
        const pane = document.querySelector('.chat').getBoundingClientRect();
        const box = selector => {
          const element = document.querySelector(selector);
          if (!element) throw Error('Missing ' + selector);
          const frame = element.getBoundingClientRect();
          return { left: frame.left - pane.left, width: frame.width,
            client: element.clientWidth, scroll: element.scrollWidth };
        };
        const folded = document.querySelector('#folded .fold-line');
        const edge = folded.getBoundingClientRect();
        const foldAt = x => document.elementFromPoint(pane.left + x, (edge.top + edge.bottom) / 2)
          ?.closest('.fold-line') === folded;
        const ordinal = box('#context-origin .turn-number');
        const citationOrdinal = box('#citation-only .turn-number');
        return { region: box('#reading-shell'), scroll: box('#reader'), rail: box('.reading-vertical-rail'),
          body: box('.answer'), table: box('.answer .table-wrap'),
          question: box('#context-origin .question-text'), citation: box('.sent-summaries'),
          citationOnly: box('#citation-only .sent-summaries'), footer: box('.turn-footer'),
          startDivider: box('.answer-start-divider'), ordinalRight: ordinal.left + ordinal.width,
          citationOrdinalRight: citationOrdinal.left + citationOrdinal.width,
          foldedLeft: edge.left - pane.left, foldedLeftHit: [foldAt(7), foldAt(9)] };
      });
      for (const section of ['body', 'table', 'question', 'citation', 'citationOnly', 'footer', 'startDivider']) {
        assert.equal(actual[section].left, 56, JSON.stringify(actual));
      }
      assert.equal(actual.body.width, width - 113);
      assert.equal(actual.region.left, 8);
      assert.equal(actual.region.width, width - 8);
      assert.equal(actual.scroll.left, 8);
      assert.equal(actual.scroll.width, width - 8);
      assert.equal(actual.scroll.client, width - 22);
      assert.equal(actual.rail.left, width - 14);
      assert.equal(actual.rail.width, 14);
      assert.equal(actual.table.width, width - 113);
      assert.equal(actual.question.width, width - 87);
      assert.equal(actual.citation.width, width - 87);
      assert.equal(actual.citationOnly.width, width - 87);
      assert.equal(actual.footer.width, width - 74);
      assert.equal(actual.startDivider.width, width - 74);
      assert.equal(actual.ordinalRight, 46);
      assert.equal(actual.citationOrdinalRight, 46);
      assert.equal(actual.foldedLeft, 8);
      assert.deepEqual(actual.foldedLeftHit, [false, true]);
      if (width === 430) assert.ok(actual.table.scroll > actual.table.client, JSON.stringify(actual));
      console.log(JSON.stringify({ width, ...actual }));
    }
    assert.equal(await page.locator('#composer').inputValue(), '保留原稿');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
