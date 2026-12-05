'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
    const url = pathToFileURL(path.join(__dirname, 'branching.html')).href;
    await page.goto(url);
    const state = () => page.evaluate(() => branchDemo.getState());
    const turns = data => data.sessions.find(session => session.id === data.active).turns;
    const pending = data => data.followups[data.active];
    const paused = data => data.pausedFollowups[data.active];
    const field = page.getByLabel('A 的 a');
    const composer = page.locator('#composer');
    const demo = page.locator('#demo-running');
    const notice = page.getByText('表单已重新开放；排队已暂停，请检查答案后选择是否继续。', { exact: true });
    const next = { id: 'ordinary-follow-up', kind: 'queue', state: 'pending', question: '只说明下一步',
      references: [{ id: 'quote', quote: '保留的引文' }], attachments: [] };
    const first = { id: 'first', kind: 'queue', state: 'pending', question: '请批改答案', references: [], attachments: [] };

    async function seed(items, isPaused = false) {
      await page.evaluate(() => branchDemo.reset());
      await page.reload();
      await page.locator('#demo-forms').click();
      await field.fill('9');
      await page.evaluate(({ items, isPaused }) => {
        const data = branchDemo.getState();
        data.followups ||= {};
        data.pausedFollowups ||= {};
        data.followups[data.active] = items;
        data.pausedFollowups[data.active] = isPaused;
        branchDemo.setState(data);
      }, { items, isPaused });
    }

    await seed([next]);
    await composer.fill('请批改答案');
    await page.locator('#send').click();
    await notice.waitFor();
    assert.equal(await field.isDisabled(), false);
    assert.deepEqual(pending(await state()), [next]);

    await seed([first, next]);
    await composer.fill('保留尚未发送的主草稿');
    await demo.click();
    await demo.click();
    await notice.waitFor();
    const afterGrade = await state();
    assert.equal(paused(afterGrade), true);
    assert.deepEqual(pending(afterGrade), [next]);
    assert.equal(turns(afterGrade).at(-1).id, first.id);
    assert.equal(turns(afterGrade).at(-1).formResponses[0].values.Aa, '9');
    assert.equal(await field.isDisabled(), false);
    await demo.click();
    await demo.click();
    assert.deepEqual(pending(await state()), [next]);

    await page.reload();
    assert.deepEqual(pending(await state()), [next]);
    assert.equal(await notice.isVisible(), false);
    await field.fill('8');
    await page.getByRole('button', { name: '继续排队' }).click();
    const resumed = await state();
    assert.equal(paused(resumed), false);
    assert.deepEqual(pending(resumed), []);
    assert.equal(turns(resumed).at(-1).id, next.id);
    assert.equal(turns(resumed).at(-1).formResponses[0].values.Aa, '8');
    assert.equal(turns(resumed).at(-2).formResponses[0].values.Aa, '9');
    assert.deepEqual(turns(resumed).at(-1).references, next.references);
    assert.equal(await composer.inputValue(), '保留尚未发送的主草稿');

    await seed([{ ...first, question: '正常讲解' }, next]);
    await demo.click();
    await demo.click();
    assert.equal(paused(await state()), false);
    assert.deepEqual(pending(await state()), [next]);
    assert.equal(await field.isDisabled(), true);

    await seed([next], true);
    await composer.fill('请批改答案');
    await page.locator('#send').click();
    assert.equal(paused(await state()), true);
    assert.deepEqual(pending(await state()), [next]);
    assert.equal(await notice.isVisible(), false);

    await seed([first, next]);
    await demo.click();
    await page.evaluate(() => {
      window.fixtureSetItem = Storage.prototype.setItem;
      Storage.prototype.setItem = () => { throw new DOMException('fixture storage failure', 'QuotaExceededError'); };
    });
    await demo.click();
    const failed = await state();
    assert.equal(paused(failed), false);
    assert.deepEqual(pending(failed), [first, next]);
    assert.equal(turns(failed).some(turn => turn.id === first.id), false);
    await page.evaluate(() => { Storage.prototype.setItem = window.fixtureSetItem; });
    console.log('PASS grading pauses pending work until explicit resume and restores the queue on a failed save');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
