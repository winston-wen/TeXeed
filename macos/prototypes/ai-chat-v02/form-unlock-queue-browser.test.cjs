'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'branching.html')).href);
    const state = () => page.evaluate(() => branchDemo.getState());
    const turns = data => data.sessions.find(session => session.id === data.active).turns;
    const pending = data => data.followups[data.active];
    await page.evaluate(() => branchDemo.reset());
    await page.locator('#demo-forms').click();
    const field = page.getByLabel('A 的 a');
    await field.fill('保留答案');
    await page.locator('#composer').fill('先问一个问题');
    await page.locator('#send').click();
    const submitted = turns(await state()).at(-1).formResponses;
    const items = [
      { id: 'first-queued', kind: 'queue', state: 'pending', question: '排队第一条', attachments: [],
        references: [{ id: 'queued-reference', quote: '前文 24：继续阅读。' }] },
      { id: 'second-queued', kind: 'queue', state: 'pending', question: '排队第二条', references: [],
        attachments: [{ id: 'queued-note', name: 'fixture-note.txt', type: 'text/plain', data: 'fixture' }] }
    ];
    await page.evaluate(items => {
      const next = branchDemo.getState();
      next.followups ||= {};
      next.pausedFollowups ||= {};
      next.followups[next.active] = items;
      next.pausedFollowups[next.active] = false;
      branchDemo.setState(next);
    }, items);
    await page.locator('#composer').fill('保留原稿');
    await field.scrollIntoViewIfNeeded();
    const box = await field.boundingBox();
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
    const unlock = page.getByRole('button', { name: '解锁本轮题目' });
    await page.evaluate(() => {
      window.fixtureStorage = Storage.prototype.setItem;
      Storage.prototype.setItem = () => { throw new DOMException('fixture storage failure', 'QuotaExceededError'); };
    });
    await unlock.click();
    const rolledBack = await state();
    assert.equal(rolledBack.pausedFollowups[rolledBack.active], false);
    assert.deepEqual(pending(rolledBack), items);
    assert.equal(await field.isEditable(), false);
    await page.evaluate(() => { Storage.prototype.setItem = window.fixtureStorage; });
    await unlock.click();
    const notice = page.getByText('题目已解锁，排队已暂停；填写后可继续。', { exact: true });
    await notice.waitFor();
    assert.equal(await field.isEditable(), true);
    assert.deepEqual(pending(await state()), items);
    await page.locator('#demo-running').click();
    await page.locator('#demo-running').click();
    assert.deepEqual(pending(await state()), items);
    await page.reload();
    const resume = page.getByRole('button', { name: '继续排队' });
    await resume.waitFor();
    assert.deepEqual(pending(await state()), items);
    await field.fill('确认后再发送');
    await resume.click();
    assert.equal(turns(await state()).at(-1).id, items[0].id);
    await page.locator('#demo-running').click();
    const finished = await state();
    const history = turns(finished);
    assert.deepEqual(history.at(-3).formResponses, submitted);
    assert.equal(history.at(-2).formResponses[0].values.Aa, '确认后再发送');
    assert.deepEqual(history.at(-2).references, items[0].references);
    assert.deepEqual(history.at(-1).attachments, items[1].attachments);
    assert.equal(await page.locator('#composer').inputValue(), '保留原稿');
    console.log('PASS prototype manual unlock pauses, rolls back, reopens and resumes pending media in order');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
