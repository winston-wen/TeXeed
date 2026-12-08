'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/performance-fixtures/ai-display-formula-layout.json');

(async () => {
  const baseline = process.argv.includes('--baseline');
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: fixture.widths[0], height: 780 } });
    const entry = process.env.TEXEED_ORIGIN_PROTO || path.join(__dirname, 'index.html');
    await page.goto(pathToFileURL(entry).href + '?test=1');
    const parent = await page.evaluate(({ longTeX, draft }) => {
      newConversation();
      const c = current();
      const preceding = Array.from({length: 20}, (_, i) => `前述第 ${i + 1} 段。`).join('\n\n');
      const following = Array.from({length: 20}, (_, i) => `后述第 ${i + 1} 段。`).join('\n\n');
      c.turns = [{ id: 'formula-origin', question: '原式出处', answer: `${preceding}\n\n$$${longTeX}$$\n\n${following}`, sections: {} }];
      c.draft = draft;
      renderConversation();
      return c.id;
    }, fixture);
    await page.locator(baseline ? '#formula-origin .equation-number' : '#formula-origin .equation > .math').click({ button: 'right' });
    await page.locator('#branch-conversation').click();
    const child = await page.evaluate(() => ({ id: current().id, source: current().branchSource }));
    assert.equal(child.source.preview.tex, fixture.longTeX);
    if (!baseline) assert.equal(child.source.endMediaIndex, 0);
    const draft = '这条长公式的首轮草稿';
    await page.locator('#composer').fill(draft);
    const preview = page.locator('.branch-origin-view');
    const formula = preview.locator('.equation > .math');
    const records = [];
    for (const width of fixture.widths) {
      await page.setViewportSize({ width, height: 780 });
      if (baseline) {
        const old = await preview.evaluate(element => {
          const math = element.querySelector('.katex-display');
          return { width: element.getBoundingClientRect().width, available: math.clientWidth,
            required: math.scrollWidth, scrollers: element.querySelectorAll('.equation > .math').length };
        });
        assert.ok(old.required > old.available && old.scrollers === 0);
        records.push(old);
        continue;
      }
      const metrics = () => formula.evaluate(math => {
        const label = math.parentElement.querySelector('.equation-number');
        return { x: math.scrollLeft, viewport: math.clientWidth, required: math.scrollWidth,
          label: label?.textContent, labelX: label?.getBoundingClientRect().x,
          outerY: document.getElementById('reader').scrollTop };
      });
      await formula.hover();
      const before = await metrics();
      assert.ok(before.required - before.viewport > 1000);
      await page.mouse.wheel(150, 0);
      await page.waitForFunction(x => document.querySelector('.branch-origin-view .equation > .math').scrollLeft > x, before.x);
      const after = await metrics();
      assert.equal(after.labelX, before.labelX);
      assert.equal(after.label, '(19)');
      assert.equal(after.outerY, before.outerY);
      assert.equal(await page.locator('#composer').inputValue(), draft);
      records.push({ width, before, after });
    }
    if (!baseline) await page.setViewportSize({ width: fixture.widths[0], height: 780 });
    await preview.locator('#branch-origin-return').click();
    assert.equal(await page.evaluate(() => current().id), parent);
    assert.equal(await page.locator('#composer').inputValue(), fixture.draft);
    const link = page.locator(`#formula-origin .passage [data-open-child="${child.id}"]`);
    if (!baseline) {
      const row = await link.evaluate(button => {
        const equation = button.previousElementSibling;
        const math = equation?.querySelector(':scope > .math');
        const label = equation?.querySelector(':scope > .equation-number');
        if (!math || !label) return { placement: button.parentElement.outerHTML.slice(-700), previousClass: equation?.className };
        const viewport = math.getBoundingClientRect();
        const number = label.getBoundingClientRect();
        const captionStyle = getComputedStyle(label);
        const captionCenter = (number.top + number.bottom + parseFloat(captionStyle.marginBottom)) / 2;
        const reader = document.getElementById('reader').getBoundingClientRect();
        const selection = getSelection(), selected = selection.rangeCount
          ? selection.getRangeAt(0).cloneContents().querySelector('.math')?.dataset.tex : null;
        return { overflow: math.scrollWidth - math.clientWidth, belowRow: button.getBoundingClientRect().top >= equation.getBoundingClientRect().bottom,
          numberCentered: Math.abs(captionCenter - (viewport.top + viewport.bottom) / 2) < 1,
          number: label.textContent, focus: document.activeElement.matches('.app'),
          selected, offsetFromCenter: equation.getBoundingClientRect().top - (reader.top + reader.bottom) / 2 };
      });
      assert.ok(row.overflow > 1000, JSON.stringify(row));
      assert.ok(row.belowRow && row.numberCentered && row.focus, JSON.stringify(row));
      assert.equal(row.number, '(19)');
      assert.equal(row.selected, fixture.longTeX);
      assert.ok(Math.abs(row.offsetFromCenter) < 1, JSON.stringify(row));
      await page.evaluate(childId => {
        const source = state.conversations.find(chat => chat.id === childId).branchSource;
        delete source.endMediaIndex;
        source.endTextOffset = 0;
        renderConversation();
      }, child.id);
      assert.equal(await link.evaluate(button => button.previousElementSibling?.matches('.equation')), true);
      await page.evaluate(child => {
        state.conversations.find(chat => chat.id === child.id).branchSource = child.source;
        renderConversation();
      }, child);
      await page.locator('#formula-origin .equation-number').click({ button: 'right' });
      await page.locator('#branch-conversation').click();
      const second = await page.evaluate(() => current().id);
      assert.notEqual(second, child.id);
      await preview.locator('#branch-origin-return').click();
      const returned = await page.evaluate(() => {
        const equation = document.querySelector('#formula-origin .equation');
        const clip = document.getElementById('reader').getBoundingClientRect();
        const selection = getSelection();
        return {
          links: Array.from(equation.parentNode.querySelectorAll('[data-open-child]'), button => button.dataset.openChild),
          selected: selection.rangeCount ? selection.getRangeAt(0).cloneContents().querySelector('.math')?.dataset.tex : null,
          centered: Math.abs(equation.getBoundingClientRect().top - (clip.top + clip.bottom) / 2) < 1,
          windowFocus: document.activeElement.matches('.app')
        };
      });
      assert.deepEqual(returned, { links: [child.id, second], selected: fixture.longTeX, centered: true, windowFocus: true });
    }
    await link.click();
    assert.equal(await page.evaluate(() => current().id), child.id);
    assert.equal(await page.locator('#composer').inputValue(), draft);
    assert.deepEqual(await page.evaluate(() => current().branchSource), child.source);
    if (!baseline) {
      assert.equal(await formula.count(), 1);
      await page.locator('#send').click();
      assert.equal(await preview.count(), 0, await page.locator('#status').textContent());
      assert.equal(await page.locator('[data-back-origin]').count(), 0);
      assert.equal(await page.locator('#branch-upstream').isEnabled(), true);
    }
    if (process.env.TEXEED_ORIGIN_EVIDENCE) {
      fs.writeFileSync(process.env.TEXEED_ORIGIN_EVIDENCE, JSON.stringify({ records, draft, sourceNumber: 19 }, null, 2) + '\n');
    }
    console.log('PASS real draft follow-up, its formula viewport, durable draft and return to the source');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
