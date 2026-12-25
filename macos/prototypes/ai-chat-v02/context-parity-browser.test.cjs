'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.TEXEED_BROWSER_PATH ? {executablePath: process.env.TEXEED_BROWSER_PATH} : {})
  });
  try {
    const page = await browser.newPage({viewport: {width: 850, height: 700}});
    page.setDefaultTimeout(5500);
    const fixture = name => pathToFileURL(path.join(__dirname, name)).href + '?test=1';
    await page.goto(fixture('index.html'));
    await page.evaluate(() => {
      const conversation = current();
      conversation.draft = '等待中的本地草稿';
      conversation.turns = [
        {id: 'formula', question: '公式右键夹具', answer: '前述。\n\n$$E=mc^2\\label{energy}\\tag{6}$$\n\n后述。', segments: []},
        {id: 'completed-plain', question: '同文已完成夹具', answer: '等待答题的普通回答正文。', segments: []},
        {id: 'exercise', question: '等待答题夹具', answer: '等待答题的普通回答正文。', segments: [], incomplete: false,
          endReason: 'input', decision: {id: 'input', question: '写下答案。', draft: '未确认答案'}}
      ];
      renderConversation();
    });
    const menu = page.locator('#answer-menu');
    const number = page.locator('#formula .equation-number');
    await number.scrollIntoViewIfNeeded();
    await page.waitForTimeout(240);
    assert.equal(await number.textContent(), '(6)');
    await number.click({button: 'right'});
    assert.equal(await page.evaluate(() => context.preview.tex), 'E=mc^2\\label{energy}\\tag{6}');
    assert.equal(await page.locator('#copy-selection').isEnabled(), true);
    assert.equal(await page.locator('#revise-here').isVisible(), true);
    const equation = page.locator('#formula .equation');
    const gap = await equation.evaluate(element => {
      const math = element.querySelector('.math').getBoundingClientRect();
      const label = element.querySelector('.equation-number').getBoundingClientRect();
      return {x: (math.right + label.left) / 2, y: (label.top + label.bottom) / 2};
    });
    await page.evaluate(() => {
      const range = document.createRange();
      range.selectNodeContents(document.querySelector('#formula .answer p'));
      getSelection().removeAllRanges();
      getSelection().addRange(range);
    });
    await page.mouse.click(gap.x, gap.y, {button: 'right'});
    assert.equal(await page.evaluate(() => getSelection().isCollapsed), true);
    assert.equal(await page.evaluate(() => context.preview), null);
    assert.equal(await page.locator('#copy-selection').isDisabled(), true);
    assert.equal(await page.locator('#branch-conversation').isDisabled(), true);
    assert.equal(await page.locator('#bookmark-selection').isDisabled(), true);
    assert.match(await page.evaluate(() => context.paragraph), /E=mc\^2/);
    const waiting = page.locator('#exercise .answer p').getByText('等待答题的普通回答正文。');
    await waiting.scrollIntoViewIfNeeded();
    await page.waitForTimeout(240);
    await waiting.click({button: 'right'});
    assert.deepEqual(await menu.locator('button:visible').allTextContents(),
      ['批注到当前会话', '开辟新会话', '添加标签', '复制所选', '复制所在段落']);
    const plus = page.locator('#options-button');
    // The reading view receives Escape until a menu row has focus.
    await page.keyboard.press('Escape');
    assert.ok(await menu.isVisible());
    await menu.locator('button:visible:enabled').first().hover();
    await page.keyboard.press('Escape');
    assert.ok(await menu.isHidden());
    await plus.click();
    const rows = await page.locator('#options button:visible').allTextContents();
    assert.ok(rows.length);
    await plus.click();
    await plus.click({button: 'right'});
    assert.deepEqual(await page.locator('#options button:visible').allTextContents(), rows);
    assert.equal(await page.locator('#composer').inputValue(), '等待中的本地草稿');
    await plus.click();
    await waiting.scrollIntoViewIfNeeded();
    await page.waitForTimeout(240);
    async function openWaitingMenu() {
      const point = await waiting.evaluate(element => {
        const range = document.createRange();
        range.setStart(element.firstChild, 0);
        range.setEnd(element.firstChild, 4);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
        const rect = range.getBoundingClientRect();
        return {x: rect.left + rect.width / 2, y: rect.top + rect.height / 2};
      });
      await page.mouse.click(point.x, point.y, {button: 'right'});
    }
    await openWaitingMenu();
    await page.locator('#annotate').click();
    await page.locator('#annotation-input').fill('等待时的批注');
    await page.locator('#send-annotation').click();
    assert.equal(await page.evaluate(() => current().entries.at(-1).quote), '等待答题');
    await openWaitingMenu();
    await page.locator('#bookmark-selection').click();
    await page.locator('#bookmark-name').fill('等待时的标签');
    await page.locator('#bookmark-save').click();
    assert.equal(await page.evaluate(() => current().bookmarks.at(-1).quote), '等待答题');
    await openWaitingMenu();
    await page.locator('#branch-conversation').click();
    assert.equal(await page.evaluate(() => current().branchSource.quote), '等待答题');
    await page.locator('#branch-origin-return').click();
    assert.equal(await waiting.isVisible(), true);
    assert.equal(await page.locator('#composer').inputValue(), '等待中的本地草稿');
    assert.equal(await page.locator('#exercise textarea[data-decision-input]').inputValue(), '未确认答案');

    await page.goto(fixture('branching.html'));
    const attachments = page.locator('#attach-toggle');
    await attachments.click({button: 'right'});
    const actions = page.locator('#attach-menu button:visible');
    assert.deepEqual(await actions.allTextContents(), ['上传文件', '引用文件', '引用文件夹']);
    assert.equal(await actions.first().getAttribute('title'), '保存文本、图片或 PDF 的内容快照。');
    await attachments.click();
    assert.equal(await page.locator('#attach-menu').isHidden(), true);
    console.log('PASS browser display formula number and gap, waiting menu, plus gestures and draft');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
