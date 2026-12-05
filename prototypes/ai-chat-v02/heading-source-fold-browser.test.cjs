'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
  try {
    const page = await browser.newPage({ viewport: { width: 920, height: 760 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(async () => {
      await document.fonts.ready;
      const lead = Array.from({ length: 24 }, () => '前文用于验证视口。').join('\n\n');
      const tail = Array.from({ length: 24 }, () => '后文用于验证视口。').join('\n\n');
      const answer = [lead, '# 独立标题', '独立正文', '# 父标题', '父级正文', '## 兄弟标题', '兄弟正文',
                      '## 下级标题', '下级正文', '### 目标标题', '目标正文', '# 收尾', tail].join('\n\n');
      const turn = { id: 'heading-source', question: '检查回源', answer, sections: {} };
      current().turns = [turn];
      current().draft = '保留草稿';
      renderConversation();
      const ids = Array.from(document.querySelectorAll('#heading-source .heading-toggle'), el => el.dataset.section);
      const [independent, parent, sibling, child, target] = ids;
      for (const id of [independent, parent, sibling, child, target]) turn.sections[id] = true;
      window.fixture = { parentID: current().id, independent, parent, sibling, child, target };
      openBranchFrom({ turn: turn.id, block: target, quote: '目标标题' });
    });
    await page.locator('#branch-origin-return').click();
    const actual = await page.evaluate(() => {
      const f = window.fixture, turn = current().turns[0], viewport = $('reader').getBoundingClientRect();
      return {
        sameConversation: current().id === f.parentID,
        folded: [f.independent, f.parent, f.sibling, f.child, f.target].map(id => turn.sections[id]),
        bodyVisible: Array.from(document.querySelectorAll('.passage')).some(p => !p.hidden && p.textContent === '目标正文'),
        centered: Math.abs(document.getElementById(f.target).getBoundingClientRect().top - viewport.top - viewport.height / 2) < 26,
      };
    });
    assert.deepEqual(actual, { sameConversation: true, folded: [true, false, true, false, true], bodyVisible: false, centered: true });
    assert.equal(await page.locator('#composer').inputValue(), '保留草稿');
    console.log('PASS heading source reveals only ancestors, centers the heading, and preserves draft');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
