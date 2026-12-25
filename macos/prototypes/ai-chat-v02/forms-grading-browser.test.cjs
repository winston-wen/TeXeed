'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
(async () => {
  const browser = await chromium.launch({ headless: true, ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
    const errors = []; page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'branching.html')).href);
    await page.evaluate(() => branchDemo.reset());
    await page.locator('#demo-forms').click();
    await page.getByLabel('A 的 a').fill('83');
    await page.getByLabel('A 的 b').fill('99');
    const gradeField = page.getByLabel('A 的 b');
    const ungradedInput = await gradeField.boundingBox();
    const ungradedColumn = await gradeField.locator('xpath=ancestor::td').boundingBox();
    const originalRow = await page.getByLabel('A 的 b').locator('xpath=ancestor::tr').boundingBox();
    await page.locator('#composer').fill('请批改我的答案');
    await page.locator('#send').click();
    assert.equal(await page.getByLabel('A 的 a').isEditable(), true, '判题后表单重新开放');
    const incorrect = page.locator('.exercise-verdict[title="AI 判定：错误"]');
    const correct = page.locator('.exercise-verdict[title="AI 判定：正确"]');
    assert.equal(await correct.textContent(), '✓');
    assert.equal(await incorrect.textContent(), '✕');
    assert.equal(await incorrect.getAttribute('aria-label'), 'AI 判定：错误');
    assert.equal(await page.getByLabel('A 的 b').getAttribute('aria-description'), 'AI 判定：错误');
    const { inputBox, markBox, gradedRow } = await incorrect.evaluate(async mark => {
      await document.fonts.ready;
      await new Promise(requestAnimationFrame);
      const input = mark.parentElement.querySelector('input');
      return { inputBox: input.getBoundingClientRect().toJSON(), markBox: mark.getBoundingClientRect().toJSON(),
        gradedRow: input.closest('tr').getBoundingClientRect().toJSON() };
    });
    assert.ok(markBox.x >= inputBox.x + inputBox.width && Math.abs(markBox.y + markBox.height / 2 - inputBox.y - inputBox.height / 2) < 1,
      '判定在输入框旁居中 ' + JSON.stringify({ inputBox, markBox }));
    assert.ok(Math.abs(originalRow.height - gradedRow.height) < 1, '判定不增加行高');
    const liveColumn = await gradeField.locator('xpath=ancestor::td').boundingBox();
    assert.ok(Math.abs(liveColumn.width - ungradedColumn.width) < .05, '就地判题保持列宽');
    assert.ok(Math.abs(ungradedInput.width - inputBox.width - markBox.width - 7) < .05 &&
      Math.abs(markBox.height - 19.5) < .05, '输入框让出标记和两侧边距');
    await page.reload();
    const coldColumn = await gradeField.locator('xpath=ancestor::td').boundingBox();
    assert.ok(coldColumn.width > liveColumn.width, '重新打开已判题会话时将标记计入列宽');
    assert.equal(await incorrect.textContent(), '✕');
    if (process.env.TEXEED_SCREENSHOT_PATH) { await page.getByLabel('A 的 a').scrollIntoViewIfNeeded(); await page.screenshot({ path: process.env.TEXEED_SCREENSHOT_PATH }); }
    await page.getByLabel('A 的 b').fill('10');
    assert.equal(await incorrect.count(), 0, '修改后旧判断不再标在新答案上');
    assert.equal(await page.getByLabel('A 的 b').getAttribute('aria-description'), null, '旧判定从字段辅助说明中清除');
    await page.getByLabel('A 的 b').fill('99');
    assert.equal(await incorrect.count(), 0, '改回原值也不恢复旧标记');
    await page.getByLabel('A 的 b').fill('10');
    await page.reload();
    assert.equal(await page.getByLabel('A 的 b').inputValue(), '10');
    assert.equal(await page.getByLabel('A 的 b').isEditable(), true, '刷新保留修改与开放状态');
    await page.locator('#composer').fill('继续讲解');
    await page.locator('#send').click();
    assert.equal(await page.getByLabel('A 的 b').isEditable(), false, '再次发送后冻结');
    let s = await page.evaluate(() => branchDemo.getState());
    const turns = s.sessions.find(item => item.id === s.active).turns;
    assert.equal(turns.at(-2).formAssessment.fields.Ab.value, '99', '保留上次判题的原答案');
    assert.equal(turns.at(-1).formResponses[0].values.Ab, '10', '再次提交保存新答案');
    await page.locator('#composer').fill('再帮我批改');
    await page.locator('#send').click();
    assert.equal(await page.getByLabel('A 的 b').isEditable(), true, '针对之前的提交再次判题后开放');
    assert.equal(await correct.count(), 2);
    s = await page.evaluate(() => branchDemo.getState());
    assert.equal(s.sessions.find(item => item.id === s.active).turns.filter(turn => turn.formAssessment).length, 2);
    await page.evaluate(() => branchDemo.reset());
    await page.locator('#demo-forms').click();
    await page.getByLabel('A 的 a').fill('83');
    await page.locator('#send').click();
    assert.equal(await page.getByLabel('A 的 a').isEditable(), true, '示例练习可在未明确要求批改时判题并重开');
    assert.equal(await correct.count(), 1);
    await page.evaluate(() => {
      const state = branchDemo.getState();
      const assessed = state.sessions.find(item => item.id === state.active).turns.find(turn => turn.formAssessment);
      Object.assign(assessed.formAssessment.fields.Aa, { result: 'uncertain', comment: '请重新计算' });
      branchDemo.setState(state);
    });
    const uncertain = page.locator('.exercise-verdict').filter({ hasText: /^\?$/ });
    assert.equal(await uncertain.getAttribute('title'), 'AI 判定：待核实\n请重新计算');
    assert.equal(await page.getByLabel('A 的 a').getAttribute('aria-description'), 'AI 判定：待核实\n请重新计算');
    assert.deepEqual(errors, []);
    console.log('PASS grading: inline marks, edit invalidation, persistence, resubmission and later regrading.');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
