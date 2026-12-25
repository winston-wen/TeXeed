'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try {
  ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright'));
} catch {
  console.log('SKIP composer grid browser: Playwright unavailable');
  process.exit(0);
}

async function composerInk(page) {
  const shell = page.locator('.composer-shell > .code-editor');
  const image = (await shell.screenshot()).toString('base64');
  return page.evaluate(async image => {
    const editor = document.querySelector('.composer-shell > .code-editor');
    const field = editor.querySelector('textarea');
    const labels = [...editor.querySelectorAll('.line-numbers span')];
    const style = getComputedStyle(field);
    const screenshot = new Image();
    screenshot.src = 'data:image/png;base64,' + image;
    await screenshot.decode();
    const canvas = document.createElement('canvas');
    canvas.width = screenshot.width;
    canvas.height = screenshot.height;
    const context = canvas.getContext('2d');
    context.drawImage(screenshot, 0, 0);
    const pixels = context.getImageData(0, 0, canvas.width, canvas.height).data;
    const origin = editor.getBoundingClientRect();
    const scale = canvas.width / origin.width;
    function ink(left, right, top, bottom) {
      let upper = Infinity, lower = -Infinity;
      for (let x = Math.ceil(left * scale); x < Math.floor(right * scale); x++) {
        const background = pixels[x * 4];
        for (let y = Math.ceil(top * scale); y < Math.min(canvas.height, Math.floor(bottom * scale)); y++) {
          const red = pixels[(y * canvas.width + x) * 4];
          if (Math.abs(red - background) < 26) continue;
          upper = Math.min(upper, y);
          lower = Math.max(lower, y);
        }
      }
      return Number.isFinite(upper) ? [upper / scale, (lower + 1) / scale] : null;
    }
    const digitLeft = field.getBoundingClientRect().left - origin.left + parseFloat(style.paddingLeft);
    const rows = labels.map(label => {
      const rect = label.getBoundingClientRect();
      const top = Math.max(0, rect.top - origin.top);
      const bottom = top + parseFloat(style.lineHeight);
      const right = rect.right - origin.left;
      return {
        number: label.textContent,
        gutter: ink(Math.max(0, right - 12), right, top, bottom),
        text: ink(digitLeft, digitLeft + 11, top, bottom)
      };
    });
    return { rows, inputFont: style.font, gutterFont: getComputedStyle(labels[0]).font };
  }, image);
}

async function checkLineNumbers(page) {
  const field = page.locator('#composer');
  await field.fill('');
  await field.blur();
  await page.evaluate(() => document.fonts.ready);
  const empty = await composerInk(page);
  await field.fill('1\n2\n3');
  await field.blur();
  const typed = await composerInk(page);
  assert.equal(empty.gutterFont, empty.inputFont);
  assert.equal(typed.gutterFont, empty.gutterFont);
  assert.deepEqual(typed.rows.map(row => row.number), ['1', '2', '3']);
  for (const [index, row] of typed.rows.entries()) {
    assert.deepEqual(row.gutter, empty.rows[index].gutter, 'A reserved number moved when text was entered');
    assert(row.gutter && row.text, 'The actual screenshot must contain both digits');
    assert(row.gutter.every((edge, i) => Math.abs(edge - row.text[i]) <= 1), JSON.stringify(row));
  }
  await field.fill('');
  await field.blur();
  assert.deepEqual(await composerInk(page), empty);
}

async function checkNumericWrap(page) {
  const field = page.locator('#composer');
  const draft = '123 '.repeat(38);
  const size = width => field.evaluate((node, width) => { node.style.width = width ? width + 'px' : ''; updateEditor(node); }, width);
  const geometry = () => field.evaluate(node => {
    const style = getComputedStyle(node);
    const editor = node.closest('.code-editor');
    const outer = editor.getBoundingClientRect();
    const inner = node.getBoundingClientRect();
    const top = parseFloat(style.paddingTop), bottom = parseFloat(style.paddingBottom);
    return [parseFloat(style.paddingLeft), node.clientWidth - parseFloat(style.paddingRight),
      Math.max(0, node.scrollHeight - node.clientHeight), inner.top - outer.top + top, inner.height - top - bottom,
      outer.bottom - inner.bottom + bottom, editor.querySelector('.line-numbers').clientHeight];
  });
  await field.fill('');
  await size(320);
  assert.deepEqual(await geometry(), [2, 306, 0, 12, 60, 9, 81]);
  await field.fill(draft);
  assert.deepEqual(await geometry(), [2, 292, 40, 12, 60, 9, 81]);
  const tint = index => page.waitForFunction(alpha => getComputedStyle(
    document.querySelector('#composer'), '::-webkit-scrollbar-thumb').backgroundColor === `rgba(249, 204, 108, ${alpha})`, index);
  await field.evaluate(node => { node.scrollTop = 0; });
  await tint(0.35);
  await field.evaluate(node => { node.scrollTop = 1000; });
  await tint(0.75);
  const rail = await field.evaluate(node => [node.scrollTop, node.clientHeight, getComputedStyle(node, '::-webkit-scrollbar').width,
    getComputedStyle(node, '::-webkit-scrollbar-thumb').minHeight]);
  assert.deepEqual(rail, [40, 81, '14px', '24px']);
  await tint(0.35);
  await size(650);
  assert.deepEqual(await geometry(), [2, 636, 0, 12, 60, 9, 81]);
  assert.equal(await field.inputValue(), draft);
  await size(320);
  assert.deepEqual(await geometry(), [2, 292, 40, 12, 60, 9, 81]);
  await field.fill('');
  assert.deepEqual(await geometry(), [2, 306, 0, 12, 60, 9, 81]);
  await size(0);
  await field.fill('一二三四五\n甲乙丙丁戊\n三\n四\n五');
  const box = await field.boundingBox();
  for(const [x,y] of [[56,7],[56,77],[box.width-20,22]]){
    await field.evaluate(node=>{node.setSelectionRange(8,8);node.scrollTop=0;});
    await page.locator('#options-button').focus();
    await page.mouse.click(box.x+x,box.y+y);
    assert.deepEqual(await field.evaluate(node=>[node===document.activeElement,node.selectionStart,node.scrollTop,
      getComputedStyle(node).cursor]),[true,8,0,'default']);
  }
  await field.fill('');
}

async function checkFooterIcons(page) {
  for (const [id, size] of [['options-button', 16], ['composer-steer', 16], ['composer-enqueue', 16], ['send', 14]]) {
    const [button, glyph, stroke] = await page.locator('#' + id).evaluate(control => {
      const icon = control.querySelector('svg');
      return [control.getBoundingClientRect().toJSON(), icon.getBoundingClientRect().toJSON(),
        parseFloat(getComputedStyle(icon).strokeWidth)];
    });
    assert.deepEqual([button.width, button.height, glyph.width, glyph.height, stroke], [24, 24, size, size, 1.6]);
    assert(Math.abs(button.top + button.height / 2 - glyph.top - glyph.height / 2) < 0.25);
  }
}

async function checkPanelGuides(page, width) {
  const geometry = await page.evaluate(() => {
    const rect = selector => document.querySelector(selector).getBoundingClientRect();
    const panel = rect('.composer-shell'), editor = rect('.composer-shell > .code-editor');
    const gutter = rect('.composer-shell .line-numbers'), first = rect('#composer-steer');
    const second = rect('#composer-enqueue'), footer = rect('.composer-toolbar');
    const primary = rect('.composer-primary'), secondary = rect('.composer-secondary');
    const send = rect('#send');
    return {
      margins: [editor.left - panel.left, panel.right - editor.right],
      gutter: [gutter.width, gutter.right - rect('#composer').left],
      actions: [first.top - editor.top, second.top - first.bottom, first.right - send.right, second.right - send.right],
      footer: [footer.height, primary.top - footer.top, primary.left - editor.left, editor.right - send.right],
      rows: [primary.top, secondary.top],
      controls: [...document.querySelectorAll('.composer-primary > button,.composer-primary > select,.composer-badges > button,.models > *,.composer-output > *')]
        .filter(el => el.getClientRects().length).map(el => el.id)
    };
  });
  assert.deepEqual(geometry.margins, [21, 15]);
  assert.deepEqual(geometry.gutter, [33, 0]);
  assert.deepEqual(geometry.actions, [8, 7, 0, 0]);
  const compact = width < 440;
  assert.deepEqual(geometry.footer, [compact ? 65 : 39, 4, 11, 11]);
  assert.equal(geometry.rows[1] - geometry.rows[0], compact ? 26 : 0);
  assert.deepEqual(geometry.controls, ['entries-button', 'attachments-button', 'options-button', 'permission',
    'context-usage', 'composer-workspace', 'model', 'effort', 'send']);
  for (const light of [true, false]) {
    await page.evaluate(light => document.documentElement.dataset.theme = light ? 'light' : 'dark', light);
    const lines = () => page.evaluate(() => ['.composer-badges', '.composer-shell'].map(
      selector => getComputedStyle(document.querySelector(selector)).borderTopColor));
    await page.locator('#entries-button').focus();
    const inner = light ? 'rgb(216, 222, 228)' : 'rgb(64, 56, 56)';
    assert.deepEqual(await lines(), [light ? 'rgb(208, 215, 222)' : 'rgb(91, 83, 83)', inner]);
    await page.locator('#composer').focus();
    assert.deepEqual(await lines(), [light ? 'rgb(9, 105, 218)' : 'rgb(201, 121, 140)', inner]);
  }
  await page.locator('#attachments-button').click();
  await page.locator('#prototype-attachments').setInputFiles({ name: 'draft.txt', mimeType: 'text/plain', buffer: Buffer.from('sample') });
  assert.equal(await page.locator('#attachments-button').textContent(), '附件 · 1');
  assert.match(await page.locator('#attachments-list').textContent(), /draft\.txt/);
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('#attachments-dialog').evaluate(dialog => dialog.matches(':popover-open')), true);
  assert.equal(await page.evaluate(() => document.activeElement.id), 'attachments-button');
  await page.locator('#close-attachments').click();
  assert.equal(await page.locator('#attachments-dialog').evaluate(dialog => dialog.matches(':popover-open')), false);
  assert.equal(await page.evaluate(() => document.activeElement.tagName), 'BODY');
}

async function checkTextButtons(browser) {
  const page = await browser.newPage({ viewport: { width: 572, height: 850 }, deviceScaleFactor: 2 });
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  try {
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
    await page.evaluate(() => document.fonts.ready);
    const check = async (minimumDigits, compact) => {
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      const controls = await page.evaluate(() => {
        const footer = document.querySelector('.composer-toolbar').getBoundingClientRect();
        const primary = document.querySelector('.composer-primary').getBoundingClientRect();
        const secondary = document.querySelector('.composer-secondary').getBoundingClientRect();
        return ['entries-button', 'attachments-button'].map(id => {
          const button = document.getElementById(id), frame = button.getBoundingClientRect();
          const range = document.createRange();
          range.selectNodeContents(button);
          const ink = range.getBoundingClientRect();
          return { title: button.textContent, offset: secondary.top - primary.top,
            fits: ink.left >= frame.left + 4.75 && ink.right <= frame.right - 4.75 && frame.right <= footer.right };
        });
      });
      for (const control of controls) {
        assert.match(control.title, new RegExp(' · [0-9]{' + minimumDigits + ',}$'));
        assert(control.fits, 'Full caption with horizontal padding: ' + control.title);
        if (compact != null) assert.equal(control.offset, compact ? 26 : 0);
      }
    };
    await check(1, null);
    await page.locator('#composer').fill('保留未发送草稿');
    await page.waitForFunction(() => {
      const state = JSON.parse(localStorage.getItem('texeed-ai-baseline-v02-visual-test'));
      return state.conversations.find(c => c.id === state.active)?.draft === '保留未发送草稿';
    });
    await page.addInitScript(() => {
      const key = 'texeed-ai-baseline-v02-visual-test';
      const state = JSON.parse(localStorage.getItem(key));
      for (const conversation of state.conversations) {
        conversation.entries = Array.from({ length: 128 }, (_, n) => ({ id: 'fixture-' + n, number: n + 1,
          title: '引文', question: '', sources: [] }));
        conversation.prototypeAttachments = Array.from({ length: 128 }, (_, n) => ({ name: '记录' + n + '.txt', size: 1 }));
      }
      localStorage.setItem(key, JSON.stringify(state));
    });
    await page.reload();
    await page.evaluate(() => document.fonts.ready);
    assert.deepEqual(errors, []);
    await check(3, null);
    await page.setViewportSize({ width: 380, height: 850 });
    await check(3, true);
    await page.setViewportSize({ width: 260, height: 850 });
    await check(3, null);
    await page.setViewportSize({ width: 572, height: 850 });
    await check(3, null);
    assert.equal(await page.locator('#composer').inputValue(), '保留未发送草稿');
  } finally { await page.close(); }
}

async function checkReferenceClipping(browser) {
  const page = await browser.newPage({viewport:{width:970,height:790}});
  try {
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');
    await page.locator('#composer').fill('先不发送');
    await page.evaluate(()=>{
      $('model').replaceChildren(new Option('Offline Fixture','fixture'));
      $('effort').replaceChildren(new Option('服务端默认',''));
      $('composer-workspace').textContent='GPT';
      $('context-usage').textContent='—';
    });
    const sample=async()=>{
      await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
      return page.evaluate(()=>{
        const box = selector => document.querySelector(selector).getBoundingClientRect();
        const attachments=box('#attachments-button'),clip=box('.composer-badges');
        return {height:box('.composer-toolbar').height,full:attachments.width,
          visible:Math.max(0,Math.min(attachments.right,clip.right)-attachments.left),
          referenceRight:box('#entries-button').right, clipRight:clip.right,
          modelTop:box('#model').top, attachmentTop:attachments.top};
      });
    };
    const wide=await sample();
    assert.equal(wide.visible,wide.full);
    await page.setViewportSize({width:520,height:790});
    const narrow=await sample();
    assert.equal(narrow.height,39);
    assert(narrow.modelTop > narrow.attachmentTop);
    assert(narrow.visible===narrow.full&&narrow.referenceRight<=narrow.clipRight,JSON.stringify(narrow));
    await page.setViewportSize({width:970,height:790});
    const restored=await sample();
    assert.equal(restored.visible,restored.full);
    assert.equal(await page.locator('#composer').inputValue(),'先不发送');
  } finally { await page.close(); }
}

async function checkBusyControls(page) {
  const field = page.locator('#composer');
  await page.clock.install();
  await field.fill('发送第一轮');
  await page.locator('#send').click();
  await page.locator('#stop').waitFor({state: 'visible'});
  assert.equal(await page.locator('#model').isDisabled(), true);
  assert.equal(await page.locator('#permission').isDisabled(), true);
  assert.equal(await page.locator('#options-button').isEnabled(), true);
  await field.fill('补充做法');
  await page.locator('#composer-steer').click();
  assert.equal(await field.inputValue(), '');
  assert.match(await page.locator('#thread').textContent(), /已引导当前任务：补充做法/);
  await field.fill('排在下一轮');
  await page.locator('#composer-enqueue').click();
  assert.match(await page.locator('#composer-queue-items').textContent(), /排在下一轮/);
  await field.fill('不应该清空这份未发送草稿');
  await page.clock.runFor(1800);
  await page.waitForFunction(() => current().turns.at(-1)?.prompt === '排在下一轮');
  assert.equal(await page.locator('#composer-follow-ups').isHidden(), true);
  assert.equal(await field.inputValue(), '不应该清空这份未发送草稿');
  await page.locator('#stop').click();
  assert.equal(await page.locator('#composer-enqueue').isDisabled(), true);
}

async function checkKeyboardOrder(browser) {
  const page = await browser.newPage({viewport:{width:970,height:650}});
  try {
    await page.goto(pathToFileURL(path.join(__dirname,'index.html')).href+'?preview=visual&test=1');
    const order = ['options-button','permission','entries-button','attachments-button','model','effort','send','branch-relations','bookmark-ball'];
    const composer = page.locator('#composer');
    const focus = () => page.evaluate(() => document.activeElement.id);
    for (const width of [970,520]) {
      await page.setViewportSize({width,height:650});
      await composer.fill('先不发送');
      await page.locator('#options-button').focus();
      for (const target of order.slice(1)) {
        await page.keyboard.press('Tab');
        assert.equal(await focus(),target,`${width} Tab`);
      }
      for (const target of ['composer',...order.slice(0,-1)].reverse()) {
        await page.keyboard.press('Shift+Tab');
        assert.equal(await focus(),target,`${width} Shift+Tab`);
      }
      for (const key of ['Tab','Shift+Tab']) {
        await composer.fill('先不发送');
        await composer.evaluate(node=>node.setSelectionRange(1,1));
        await page.keyboard.press(key);
        assert.equal(await focus(),'composer');
        assert.equal(await composer.inputValue(),'先\t不发送');
        assert.equal(await composer.evaluate(node=>node.selectionStart),2);
      }
    }
  } finally { await page.close(); }
}

(async () => {
  const browser = await chromium.launch({
    headless: true, ignoreDefaultArgs: ['--hide-scrollbars'],
    ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {})
  });
  try {
    const page = await browser.newPage({ viewport:{ width:850, height:760 } });
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    const field = page.locator('#composer');
    await field.focus();
    await page.keyboard.insertText('￥');
    assert.equal(await field.inputValue(), '￥');
    await page.locator('#ai-menu-button').click();
    await page.locator('#ai-settings').click();
    const toggle = page.locator('#replace-currency');
    assert.equal(await toggle.isChecked(), false);
    await toggle.check();
    await page.reload();
    assert.equal(await toggle.isChecked(), true);
    await field.focus();
    await field.press('End');
    await page.keyboard.insertText('设￥x€为整数。');
    assert.equal(await field.inputValue(), '￥设$x$为整数。');
    const ime = await page.context().newCDPSession(page);
    await ime.send('Input.imeSetComposition',{text:'£',selectionStart:1,selectionEnd:1});
    assert.equal(await field.inputValue(), '￥设$x$为整数。£');
    await ime.send('Input.insertText',{text:'£'});
    await ime.detach();
    assert.equal(await field.inputValue(), '￥设$x$为整数。$');
    await page.evaluate(() => {
      current().turns = [{id:'currency', question:'推导', answer:'设', segments:[]}];
      renderConversation();
    });
    await page.locator('#currency .turn-footer').click({button:'right'});
    await page.getByRole('menuitem',{name:'整理这一轮',exact:true}).click();
    const words = page.locator('[data-id="currency-p0"] .words');
    await words.click();
    await page.keyboard.press('End');
    await page.keyboard.insertText('￥x￥');
    assert.equal(await words.textContent(), '设$x$');
    await page.close();
    console.log('PASS typed currency in draft, IME commit and in-place revision');

    for (const width of [1200, 420]) {
      const page = await browser.newPage({ viewport: { width, height: 850 }, deviceScaleFactor: 2 });
      const errors = [];
      page.on('pageerror', error => errors.push(error.message));
      await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?preview=visual&test=1');
      await checkLineNumbers(page);
      if (width === 1200) await checkNumericWrap(page);
      await page.locator('#composer').fill('保留这份草稿');
      await checkFooterIcons(page);
      await checkPanelGuides(page, width);
      await page.reload();
      assert.equal(await page.locator('#composer').inputValue(), '保留这份草稿');
      assert.equal(await page.locator('#attachments-button').textContent(), '附件 · 1');
      const coords = await page.evaluate(() => {
        const rect = selector => document.querySelector(selector).getBoundingClientRect();
        const composer = rect('.composer-shell');
        return { left: composer.left, right: composer.right, bottom: composer.bottom, chatBottom: rect('#chat').bottom,
          readBottom: rect('#reader').bottom, top: composer.top,
          inputLeft: rect('#composer').left + parseFloat(getComputedStyle(document.querySelector('#composer')).paddingLeft),
          radius: getComputedStyle(document.querySelector('.composer-shell')).borderRadius };
      });
      assert.equal(coords.left, 0);
      assert.equal(coords.right, width);
      assert.equal(coords.bottom, coords.chatBottom);
      assert(coords.readBottom <= coords.top + 1);
      assert.equal(coords.inputLeft - coords.left, 21 + 33 + 2);
      assert.equal(coords.radius, '0px');
      await page.locator('.composer-resize').focus();
      await page.keyboard.press('ArrowUp');
      const resized = await page.locator('.composer-shell').boundingBox();
      assert(Math.abs(resized.y + resized.height - 850) < 1);
      assert.equal(await page.locator('#composer').evaluate(field => field.clientHeight), 101);
      await page.keyboard.press('Home');
      assert.equal(await page.locator('#composer').evaluate(field => field.clientHeight), 81);
      assert.equal(await page.locator('#composer').inputValue(), '保留这份草稿');
      assert.deepEqual(errors, []);
      if (width === 1200) await checkBusyControls(page);
      await page.close();
    }
    await checkTextButtons(browser);
    await checkReferenceClipping(browser);
    await checkKeyboardOrder(browser);
    console.log('PASS composer grid, painted line numbers, full text buttons, resize and persistent drafts');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
