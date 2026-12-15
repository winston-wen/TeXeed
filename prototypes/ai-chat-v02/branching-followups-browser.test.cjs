'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try { ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright')); }
catch { console.log('SKIP followups browser: Playwright unavailable'); process.exit(0); }

(async () => {
  const browser = await chromium.launch({ headless: true, ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const context = await browser.newContext({ viewport: { width: 1000, height: 800 } });
    const page = await context.newPage(), errors = [];
    const rows = page.locator('#followup-queue .followup-row');
    const questions = () => rows.locator('input').evaluateAll(nodes => nodes.map(n => n.value));
    async function drag(from, to, after = false, cancel = false, selector = '.queue-grip') {
      const a = await rows.nth(from).locator(selector).boundingBox(), b = await rows.nth(to).boundingBox();
      const x = a.x + a.width / 2;
      await page.mouse.move(x, a.y + a.height / 2);
      await page.mouse.down();
      await page.mouse.move(x, b.y + b.height * (after ? .8 : .2), { steps: 6 });
      if (cancel) await page.keyboard.press('Escape');
      await page.mouse.up();
    }
    page.on('pageerror', e => errors.push(e.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'branching.html')).href);
    await page.waitForFunction(() => !!window.branchDemo);
    await page.evaluate(() => branchDemo.reset());
    assert(await page.locator('#steer').isDisabled());
    await page.locator('#demo-running').click();
    assert(await page.locator('#demo-running-status').isVisible());
    assert(await page.locator('#steer').isEnabled());
    assert(await page.locator('#send').isDisabled());
    if (process.env.TEXEED_FOLLOWUP_SCREENSHOT) {
      await page.locator('#composer').fill('编辑区字体预览 abc 123');
      await page.evaluate(() => { const probe = document.createElement('span'); probe.id = 'font-probe'; probe.textContent = '编辑区字体预览 abc 123'; probe.style.font = getComputedStyle(document.querySelector('#composer')).font; probe.style.position = 'fixed'; probe.style.top = '0'; probe.style.opacity = '.01'; document.body.appendChild(probe); });
      const client = await context.newCDPSession(page); await client.send('DOM.enable'); await client.send('CSS.enable');
      const { root } = await client.send('DOM.getDocument'); const { nodeId } = await client.send('DOM.querySelector', { nodeId: root.nodeId, selector: '#font-probe' });
      console.log('Composer rendered fonts:', JSON.stringify((await client.send('CSS.getPlatformFontsForNode', { nodeId })).fonts)); await client.detach();
      await page.locator('#font-probe').evaluate(el => el.remove());
      await page.screenshot({ path: process.env.TEXEED_FOLLOWUP_SCREENSHOT });
      await page.setViewportSize({ width: 390, height: 800 });
      await page.screenshot({ path: process.env.TEXEED_FOLLOWUP_SCREENSHOT.replace('.png', '-narrow.png') });
      await page.setViewportSize({ width: 1000, height: 800 }); await page.locator('#composer').fill('');
    }
    await page.locator('#composer').fill('稍后再问');
    await page.locator('#composer').press('Control+Enter');
    assert.equal(await page.locator('#composer').inputValue(), '稍后再问');
    await page.locator('#enqueue').click();
    assert.equal(await page.locator('#followup-queue input').inputValue(), '稍后再问');
    assert.equal(await rows.locator('.queue-grip').count(), 0);
    assert.equal(await rows.getByRole('button', { name: /上移|下移/ }).count(), 0);
    await page.locator('#followup-queue input').fill('稍后再问具体条件');
    await page.locator('#followup-queue input').blur();
    await page.locator('#composer').fill('请解释这个符号');
    const turns = await page.locator('.turn').count();
    await page.locator('#steer').click();
    assert.equal(await page.locator('.turn').count(), turns);
    assert(await page.locator('.example-steer').filter({ hasText: '引导：请解释这个符号' }).isVisible());
    assert.equal(await page.locator('#status').textContent(), '', '示例引导进入当前轮次后应收起临时提示');
    await page.locator('#composer').fill('转为引导的消息'); await page.locator('#enqueue').click();
    if (process.env.TEXEED_FOLLOWUP_SCREENSHOT) await page.screenshot({ path: process.env.TEXEED_FOLLOWUP_SCREENSHOT.replace('.png', '-queue.png') });
    assert.equal(await rows.getByRole('button', { name: /上移|下移/ }).count(), 0);
    assert.equal(await rows.first().evaluate(el => getComputedStyle(el, '::before').content), 'none');
    await drag(1, 0, false, false, 'input');
    assert.deepEqual(await questions(), ['稍后再问具体条件', '转为引导的消息']);
    await drag(1, 0);
    assert.equal(await page.locator('#followup-queue input').first().inputValue(), '转为引导的消息');
    await page.getByRole('button', { name: '转为引导' }).first().click();
    assert(await page.locator('.example-steer').filter({ hasText: '转为引导的消息' }).isVisible());
    assert.equal(await page.locator('#status').textContent(), '', '排队消息转为引导后应收起临时提示');
    assert.equal(await page.locator('#followup-queue input').count(), 1, '转为引导后不应继续留在待处理列表');
    assert.equal(await page.locator('#followup-queue input').inputValue(), '稍后再问具体条件');
    if (process.env.TEXEED_FOLLOWUP_SCREENSHOT) await page.screenshot({ path: process.env.TEXEED_FOLLOWUP_SCREENSHOT.replace('.png', '-converted.png') });
    await page.locator('#composer').fill('保留主草稿');
    await page.reload();
    assert.equal(await page.locator('#composer').inputValue(), '保留主草稿');
    assert.equal(await page.locator('#followup-queue input').inputValue(), '稍后再问具体条件');
    assert(await page.locator('#followup-queue').getByText('待处理消息 · 已暂停').isVisible());
    await page.getByRole('button', { name: '继续', exact: true }).click();
    assert(await page.locator('.turn-question').filter({ hasText: '稍后再问具体条件' }).isVisible());
    assert(await page.locator('#followup-queue').isHidden(), '已派发的消息不应继续显示在待处理列表');
    assert.equal(await page.locator('#composer').inputValue(), '保留主草稿');
    await page.locator('#composer').fill('中断后保留'); await page.locator('#enqueue').click();
    await page.locator('#demo-stop').click();
    assert(await page.locator('#followup-queue').getByText('待处理消息 · 已暂停').isVisible());
    assert(await page.locator('#send').isEnabled());
    await page.evaluate(() => {
      const snapshot = branchDemo.getState(), current = snapshot.sessions.find(s => s.id === snapshot.active);
      current.references = [{ id: 'picked', selected: true, quote: '选中引用', comment: '附注', attachments: [] }, { id: 'left', selected: false, quote: '未选引用', attachments: [] }];
      current.attachments = [{ id: 'file', name: 'example.txt', path: 'example.txt', type: 'text/plain', data: 'data:text/plain;base64,YQ==' }];
      branchDemo.setState(snapshot);
    });
    await page.locator('#demo-running').click(); await page.locator('#composer').fill('带材料的问题'); await page.locator('#enqueue').click();
    const snapshot = await page.evaluate(() => branchDemo.getState());
    const queued = snapshot.followups[snapshot.active].at(-1);
    assert.equal(queued.references[0].comment, '附注'); assert.equal(queued.attachments[0].name, 'example.txt');
    assert.deepEqual(snapshot.sessions.find(s => s.id === snapshot.active).references.map(r => r.id), ['left']);
    await page.evaluate(() => branchDemo.reset());
    await page.reload();
    await page.locator('#demo-running').click();
    await page.locator('#composer').fill('第一条待处理'); await page.locator('#enqueue').click();
    await page.locator('#composer').fill('第二条待处理'); await page.locator('#enqueue').click();
    await page.locator('#composer').fill('另有未发送草稿');
    await page.evaluate(() => {
      window.originalStorageSetItem = Storage.prototype.setItem;
      Storage.prototype.setItem = function (key, value) {
        if (key === 'texeed-branch-reading-prototype-v1') throw new DOMException('storage unavailable', 'QuotaExceededError');
        return window.originalStorageSetItem.call(this, key, value);
      };
    });
    await drag(0, 1, true);
    assert.deepEqual(await questions(), ['第一条待处理', '第二条待处理'], '重排保存失败时应恢复原顺序');
    await page.locator('#demo-running').click();
    assert.deepEqual(await page.locator('#followup-queue input').evaluateAll(nodes => nodes.map(node => node.value)), ['第一条待处理', '第二条待处理'], '保存失败时等待消息应原样保留');
    assert.equal(await page.locator('.turn-question').filter({ hasText: '第一条待处理' }).count(), 0, '保存失败不得生成一条已发送消息');
    assert.equal(await page.locator('#composer').inputValue(), '另有未发送草稿');
    await page.evaluate(() => { Storage.prototype.setItem = window.originalStorageSetItem; });
    await page.locator('#demo-running').click(); await page.locator('#demo-running').click();
    assert.equal(await page.locator('.turn-question').filter({ hasText: '第一条待处理' }).count(), 1, '派发后应只显示一个新轮次');
    assert.deepEqual(await page.locator('#followup-queue input').evaluateAll(nodes => nodes.map(node => node.value)), ['第二条待处理'], '已派发消息从队列消失，其余消息保留');
    assert.equal(await page.locator('#composer').inputValue(), '另有未发送草稿');
    if (process.env.TEXEED_FOLLOWUP_SCREENSHOT) await page.screenshot({ path: process.env.TEXEED_FOLLOWUP_SCREENSHOT.replace('.png', '-dispatched.png') });
    await page.locator('#demo-stop').click();
    assert.equal(await page.locator('.turn-question').filter({ hasText: '第一条待处理' }).count(), 1, '中止后已进入会话的消息仍只保留一份');
    assert.deepEqual(await page.locator('#followup-queue input').evaluateAll(nodes => nodes.map(node => node.value)), ['第二条待处理'], '中止后不得把已派发消息重新放回队列');
    await page.reload();
    assert.equal(await page.locator('.turn-question').filter({ hasText: '第一条待处理' }).count(), 1, '重新打开不得重复派发');
    assert.equal(await page.locator('#followup-queue input').inputValue(), '第二条待处理');
    assert.equal(await page.locator('#composer').inputValue(), '另有未发送草稿');
    await page.evaluate(() => branchDemo.reset());
    await page.reload();
    await page.locator('#demo-running').click();
    const [a, b, c] = ['说明边界条件', '比较两种定义', '给一个反例'];
    for (const question of [a, b, c]) {
      await page.locator('#composer').fill(question);
      await page.locator('#enqueue').click();
    }
    await drag(2, 0, false, true);
    assert.deepEqual(await questions(), [a, b, c], 'Esc 应取消拖动');
    await drag(2, 0);
    assert.deepEqual(await questions(), [c, a, b]);
    await drag(1, 2, true);
    assert.deepEqual(await questions(), [c, b, a]);
    await page.reload();
    assert.deepEqual(await questions(), [c, b, a], '重开应保留重排结果');
    await page.getByRole('button', { name: '继续', exact: true }).click();
    await page.locator('#demo-running').click();
    await page.locator('#demo-running').click();
    assert(await page.locator('#followup-queue').isHidden());
    assert.deepEqual(await page.evaluate(() => {
      const state = branchDemo.getState();
      return state.sessions.find(s => s.id === state.active).turns.slice(-3).map(turn => turn.question);
    }), [c, b, a], '送入会话的顺序应与重开时的队列一致');
    assert.equal(errors.length, 0, errors.join('\n'));
    console.log('PASS followups browser');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
