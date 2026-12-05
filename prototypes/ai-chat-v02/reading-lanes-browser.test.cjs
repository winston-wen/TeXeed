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
      renderConversation();
    }, fixture);

    for (const width of [620, 430, 620]) {
      await page.setViewportSize({ width, height: 850 });
      const actual = await page.evaluate(() => {
        const pane = document.querySelector('.chat').getBoundingClientRect();
        const box = selector => {
          const element = document.querySelector(selector);
          if (!element) throw Error('Missing ' + selector);
          const frame = element.getBoundingClientRect();
          return { left: frame.left - pane.left, width: frame.width,
            client: element.clientWidth, scroll: element.scrollWidth };
        };
        return { body: box('.answer'), table: box('.answer .table-wrap'),
          citation: box('.sent-summaries'), footer: box('.turn-footer') };
      });
      for (const section of ['body', 'table', 'citation', 'footer']) {
        assert.equal(actual[section].left, 56, JSON.stringify(actual));
      }
      assert.equal(actual.body.width, width - 135);
      assert.equal(actual.table.width, width - 135);
      assert.equal(actual.citation.width, width - 109);
      assert.equal(actual.footer.width, width - 96);
      if (width === 430) assert.ok(actual.table.scroll > actual.table.client, JSON.stringify(actual));
      console.log(JSON.stringify({ width, ...actual }));
    }
    assert.equal(await page.locator('#composer').inputValue(), '保留原稿');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
