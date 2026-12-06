'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/performance-fixtures/ai-conversation-search.json');

(async () => {
 const browser = await chromium.launch({ headless: true });
 try {
  const page = await browser.newPage({ viewport: { width: 950, height: 740 } });
  await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
  await page.evaluate(data => {
   const session = current();
   session.draft = data.initialDraft;
   session.turns = data.turns.map(turn => ({
    ...turn, collapsed: Boolean(turn.foldGroup), sentAt: '2026-12-05T02:00:00Z',
    answeredAt: '2026-12-05T02:00:00Z', segments: []
   }));
   state.conversations.push({ id:'second-fixture', title:'另一栏', draft:data.otherDraft, entries:[],
    turns:data.otherTurns.map(turn => ({...turn, sentAt:'2026-12-05T02:00:00Z', answeredAt:'2026-12-05T02:00:00Z'})) });
   renderConversation(); persist();
  }, fixture);

  await page.locator('#composer').focus();
  await page.keyboard.press('Control+f');
  const input = page.locator('#search-input');
  const status = page.locator('#search-count');
  assert.equal(await input.evaluate(node => node === document.activeElement), true);
  await input.fill('回环词');
  assert.equal(await status.textContent(), '1/2');
  await page.locator('#search-prev').click();
  assert.equal(await status.textContent(), '2/2');
  assert.equal(await page.locator('#a3 .answer').isVisible(), true);
  assert.equal(await page.locator('#a2').evaluate(node => node.classList.contains('collapsed-turn')), true);
  await page.locator('#search-next').click();
  assert.equal(await status.textContent(), '1/2');

  let first = 'a1';
  for (const row of fixture.queries) {
   await input.fill(row.text);
   const index = Math.max(0, row.expected.indexOf(first));
   assert.deepEqual(await page.evaluate(() => matches.map(turn => turn.id)), row.expected, row.id);
   assert.equal(await status.textContent(), row.expected.length ? `${index + 1}/${row.expected.length}` : '0', row.id);
   first = row.expected[0];
  }

  await input.fill('撤稿旧词');
  const paragraph = page.locator('#a4 .answer .passage-body').first();
  await paragraph.click({ button: 'right' });
  await page.getByRole('menuitem', { name: '整理这一段', exact: true }).click();
  const editable = page.locator('#a4 .words[contenteditable=true]');
  await editable.fill(fixture.turns[3].answer.replace('撤稿旧词', fixture.revisedTerm));
  await page.keyboard.press('Control+s');
  await page.waitForFunction(() => document.querySelector('#search-count').textContent === '0');
  assert.equal(await input.inputValue(), '撤稿旧词');
  await input.fill(fixture.revisedTerm);
  assert.equal(await status.textContent(), '1/1');
  assert.deepEqual(await page.evaluate(() => {
   const turn = current().turns.find(turn => turn.id === 'a4');
   return [turn.answer.includes('撤稿旧词'), turnRevision.snapshot(turn).includes('改稿新词')];
  }), [true, true]);

  await input.focus();
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('#search').isHidden(), true);
  assert.equal(await page.locator('#composer').evaluate(node => node === document.activeElement), true);
  assert.equal(await page.locator('#composer').inputValue(), fixture.initialDraft);
  await page.evaluate(() => openConversation('second-fixture'));
  await page.keyboard.press('Control+f');
  assert.equal(await input.inputValue(), '');
  await input.fill('另一栏专属');
  assert.equal(await status.textContent(), '1/1');
  assert.equal(await page.locator('#composer').inputValue(), fixture.otherDraft);
  console.log('PASS ordinal search, wrapped navigation, saved revision and draft isolation');
 } finally {
  await browser.close();
 }
})().catch(error => { console.error(error); process.exitCode = 1; });
