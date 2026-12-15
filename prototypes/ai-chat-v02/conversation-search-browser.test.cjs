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
  const prev = page.locator('#search-prev');
  const next = page.locator('#search-next');
  assert.equal(await input.evaluate(node => node === document.activeElement), true);
  assert.equal(await prev.isEnabled(), true);
  assert.equal(await next.isEnabled(), true);
  const savedTheme=await page.evaluate(()=>document.documentElement.dataset.theme);
  for (const [theme,ink,line,hover] of [['dark','rgb(255, 241, 243)','rgb(64, 56, 56)','rgb(75, 66, 66)'],
                                        ['light','rgb(31, 35, 40)','rgb(208, 215, 222)','rgb(221, 244, 255)']]) {
   await page.evaluate(t=>document.documentElement.dataset.theme=t,theme);
   for(const node of [status,input,prev,next]) assert.equal(await node.evaluate(n=>getComputedStyle(n).color),ink);
   await next.hover();
   assert.deepEqual(await next.evaluate(n=>[getComputedStyle(n).borderTopColor,getComputedStyle(n).backgroundColor]),[line,hover]);
  }
  await page.evaluate(t=>{if(t)document.documentElement.dataset.theme=t;else delete document.documentElement.dataset.theme},savedTheme);
  async function verifyFirstLine(top) {
   const box = await page.evaluate(async () => {
    const reader = document.querySelector('#reader');
    reader.scrollTop = 0;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    const panel = document.querySelector('#chat').getBoundingClientRect();
    const question = document.querySelector('#a1 .question-text').getBoundingClientRect();
    const stamp = document.querySelector('#a1 .sent-time').getBoundingClientRect();
    return [question.x - panel.x, question.y - panel.y, stamp.y - question.bottom];
   });
   const expected = [56,top,23.4 - 28.125];
   assert.ok(box.every((value,i) => Math.abs(value - expected[i]) < .02), JSON.stringify(box));
  }
  await verifyFirstLine(85.54);
  const offset = await page.locator('#reader').evaluate(node => node.scrollTop);
  await next.click();
  assert.equal(await next.evaluate(node => node === document.activeElement), true);
  assert.equal(await status.textContent(), '0');
  assert.equal(await page.locator('#reader').evaluate(node => node.scrollTop), offset);
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('#search').isHidden(), true);
  await verifyFirstLine(47.29);
  assert.equal(await page.locator('#composer').evaluate(node => node === document.activeElement), true);
  await page.keyboard.press('Control+f');
  await input.fill('回环词');
  assert.equal(await status.textContent(), '1/2');
  for (const [key, target] of [['Enter','search-input'],['Shift+Tab','search-prev'],['Shift+Tab','search-next'],
   ['Shift+Tab','bookmark-ball'],['Shift+Tab','branch-relations'],['Tab','bookmark-ball'],['Tab','search-next'],
   ['Tab','search-prev'],['Tab','search-input'],['Tab','reader']]) {
   await page.keyboard.press(key);
   assert.equal(await page.evaluate(() => document.activeElement.id), target);
   if (['search-prev','search-next'].includes(target)) {
    const arrow=page.locator('#'+target);
    const box=await arrow.boundingBox(),ring=await arrow.locator('.nav-focus').boundingBox();
    assert.deepEqual([ring.x-box.x,ring.y-box.y,box.width-ring.width,box.height-ring.height],[2,2,4,4]);
   }
   assert.equal(await status.textContent(), '1/2');
  }
  await next.focus();
  await page.keyboard.down('Enter');
  assert.equal(await status.textContent(), '2/2');
  await page.keyboard.down('Enter');
  await page.keyboard.up('Enter');
  assert.equal(await status.textContent(), '1/2');
  await page.keyboard.down('Space');
  await page.keyboard.down('Space');
  assert.equal(await status.textContent(), '1/2');
  assert.equal(await next.evaluate(n=>getComputedStyle(n).opacity),'0.7');
  await page.keyboard.up('Space');
  assert.equal(await status.textContent(), '2/2');
  await prev.focus();
  await page.keyboard.press('Enter');
  assert.equal(await status.textContent(), '1/2');
  await prev.click();
  assert.equal(await prev.evaluate(node => node === document.activeElement), true);
  assert.equal(await status.textContent(), '2/2');
  assert.equal(await page.locator('#a3 .answer').isVisible(), true);
  assert.equal(await page.locator('#a2').evaluate(node => node.classList.contains('collapsed-turn')), true);
  await next.click();
  assert.equal(await status.textContent(), '1/2');
  for (const responder of ['#reader', '#composer', '#search-input']) {
   await page.locator(responder).focus();
   await page.keyboard.press('Escape');
   assert.equal(await page.locator('#search').isHidden(), true, responder);
   assert.equal(await page.locator('#composer').evaluate(node => node === document.activeElement), true, responder);
   await page.keyboard.press('Control+f');
   assert.equal(await input.inputValue(), '回环词');
  }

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
  await page.keyboard.press('Escape');
  await page.evaluate(() => {
   const oldTurn = current().turns[0];
   current().turns = [{id:'long-search-turn', question:oldTurn.question, sentAt:oldTurn.sentAt,
    answeredAt:oldTurn.answeredAt, answer:Array.from({length:55}, (_, index) => `长会话第 ${index + 1} 段，核对查找栏开合。`).join('\n\n')}];
   renderConversation();
  });
  const passage = page.getByText('长会话第 26 段，核对查找栏开合。', {exact:true});
  await passage.evaluate(node => {
   node.id = 'search-viewport-fixture';
   node.scrollIntoView({block:'center'});
  });
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  const readingY = (await passage.boundingBox()).y;
  await page.keyboard.press('Control+f');
  await page.waitForFunction(y => Math.abs(document.querySelector('#search-viewport-fixture').getBoundingClientRect().top - y) < 1, readingY, {timeout:3000});
  await input.fill('长会话第 1 段');
  assert.equal(await status.textContent(), '1/1');
  for (const key of ['Enter', 'Shift+Enter']) {
   await page.keyboard.press(key);
   assert.equal(await input.inputValue(), '长会话第 1 段');
   assert.ok(Math.abs((await passage.boundingBox()).y - readingY) < 1);
  }
  assert.equal(await input.evaluate(node => getComputedStyle(node).paddingLeft), '10px');
  await page.locator('#reader').focus();
  await page.keyboard.press('Escape');
  await page.waitForFunction(y => Math.abs(document.querySelector('#search-viewport-fixture').getBoundingClientRect().top - y) < 1, readingY, {timeout:3000});
  assert.equal(await page.locator('#search').isHidden(), true);
  await page.setViewportSize({ width:380, height:727 });
  await page.keyboard.press('Control+f');
  await input.fill('0123456789'.repeat(13)+'尾');
  const position = () => input.evaluate(async field => {
   await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
   return [field.scrollLeft,field.selectionStart,field.selectionEnd];
  });
  await page.keyboard.press('End');
  const [offsetEnd] = await position();
  assert.ok(offsetEnd > 0);
  for(const [key,offset,start,end] of [
   ['Shift+ArrowLeft',offsetEnd,130,131],['ArrowLeft',offsetEnd,130,130],
   ['Home',0,0,0],['Shift+End',offsetEnd,0,131],['ArrowRight',offsetEnd,131,131],
   ['Control+a',offsetEnd,0,131],['ArrowLeft',0,0,0],['Control+a',0,0,131]
  ]){
   await page.keyboard.press(key);
   assert.deepEqual(await position(),[offset,start,end],key);
  }
  await page.keyboard.press('Escape');
  assert.equal(await page.evaluate(()=>document.activeElement.id),'composer');
  await page.keyboard.press('Control+f');
  assert.deepEqual(await position(),[offsetEnd,0,131]);
  await page.keyboard.press('End');
  await page.keyboard.press('Shift+Home');
  assert.deepEqual(await position(),[0,0,131]);
  await page.keyboard.press('End');
  await next.click();
  assert.equal((await position())[0], offsetEnd);
  await page.keyboard.press('Control+f');
  assert.deepEqual(await position(), [offsetEnd,0,131]);
  await page.keyboard.press('Home');
  assert.deepEqual(await position(), [0,0,0]);
  await prev.click();
  assert.equal((await position())[0], 0);
  await page.keyboard.press('Control+f');
  await input.evaluate(field => {
   const clipboardData = new DataTransfer();
   clipboardData.setData('text/plain','abc\r\ndef');
   field.dispatchEvent(new ClipboardEvent('paste',{clipboardData,bubbles:true,cancelable:true}));
  });
  assert.equal(await input.inputValue(), 'abc');
  assert.deepEqual(await position(), [0,0,3]);
  console.log('PASS ordinal search, wrapped navigation, saved revision and draft isolation');
 } finally {
  await browser.close();
 }
})().catch(error => { console.error(error); process.exitCode = 1; });
