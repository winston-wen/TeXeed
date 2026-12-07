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
    await page.evaluate(() => {
      current().turns = [{ id:'mixed', question:'检查键盘', answer:
        '# 主标题 $x^2$ 接公式\n\n正文公式 $a+b$ 再看 \\eqref{mark}\n\n## 子标题 $y_1$ 子段\n\n二级说明\n\n' +
        '$$a+b=c\\label{mark}$$\n\n# 文末标题\n\n' + '后文便于对齐。\n\n'.repeat(30) },
        { id:'next', question:'下一问', answer:'下一轮说明' }];
      renderConversation();
    });
    const primary = page.locator('#mixed h1 .heading-toggle').first();
    const secondary = page.locator('#mixed h2 .heading-toggle').first();
    await secondary.click();
    assert.equal(await secondary.getAttribute('aria-expanded'), 'false');
    assert.equal(await secondary.evaluate(el=>document.activeElement===el), true);
    await page.keyboard.press('Space');
    assert.equal(await secondary.getAttribute('aria-expanded'), 'false');
    await page.keyboard.press('Enter');
    assert.equal(await secondary.getAttribute('aria-expanded'), 'true');
    assert.equal(await secondary.evaluate(el=>document.activeElement===el), true);
    await page.keyboard.press('Shift+Tab');
    assert.equal(await page.evaluate(()=>document.activeElement.matches('#mixed .answer')), true);
    await page.keyboard.press('Shift+Tab');
    assert.equal(await page.evaluate(()=>document.activeElement.matches('#mixed .sent-time')), true);
    const prose=page.locator('#mixed .passage p').filter({hasText:'正文公式'}).first();
    await prose.click({position:{x:12,y:12}});
    assert.equal(await page.evaluate(()=>document.activeElement.matches('#mixed .answer')), true);
    await page.keyboard.press('Tab');
    assert.equal(await page.evaluate(()=>document.activeElement.id), 'mixed-divider');
    await page.keyboard.press('Tab');
    assert.equal(await page.evaluate(()=>document.activeElement.id), 'next-question');
    await primary.locator('.math').click();
    assert.equal(await primary.getAttribute('aria-expanded'), 'false');
    assert.equal(await primary.evaluate(el=>document.activeElement===el), true);
    assert.equal(await secondary.isVisible(), false);
    const paints = await primary.evaluate(el=>{
      const colors=()=>[el.querySelector('.heading-marker'),el.querySelector('.heading-label'),el.querySelector('.heading-collapsed')]
        .map(node=>getComputedStyle(node).color);
      const root=document.documentElement;
      const theme=root.dataset.theme;
      root.dataset.theme='dark';const dark=colors();
      root.dataset.theme='light';const light=colors();
      if(theme)root.dataset.theme=theme;else delete root.dataset.theme;
      return {dark,light};
    });
    assert.deepEqual(paints.dark,['rgb(216, 192, 155)','rgb(255, 241, 243)','rgb(195, 183, 184)']);
    assert.deepEqual(paints.light,['rgb(139, 100, 40)','rgb(31, 35, 40)','rgb(101, 109, 118)']);
    assert.equal(await page.locator('#composer').inputValue(), '保留草稿');
    console.log('PASS inline heading link focus, TeX hit, Tab/Shift+Tab, Enter and Space');

  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
