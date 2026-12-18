'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
  try {
    const page = await browser.newPage({ viewport: { width: 920, height: 760 } });
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => {
      newConversation();
      current().turns = [{
        id: 'files', question: '随机数说明和证明分别在哪一行？',
        answer: [
          '说明在 `ledger-rng.md`，证明在 `./笔记\\证明.TeX:42–44`。草稿见 `例子.MD:2`。',
          '同名文件需要区分 `附录.tex` 与 `甲/附录.tex:2—3`。也可预览 `main.tex:5-7`。',
          '不要改写 `../附录.tex`、`甲/../附录.tex`、`C:\\main.tex`、`/main.tex`、`\\\\server\\main.tex` 或 `notes.txt`。',
          '```text\nledger-rng.md\n```'
        ].join('\n\n')
      }];
      current().draft = '保留这条草稿';
      window.reads = [];
      Object.assign(DATA.sourceFiles, {
        '甲/附录.tex': '甲一\n甲二\n甲三', '乙/附录.tex': '乙一',
        '书稿/例子.md': '已保存的版本'
      });
      Object.defineProperty(DATA.sourceFiles, '笔记/证明.tex', {
        enumerable: true, get() {
          window.reads.push('proof');
          return Array.from({ length: 90 }, (_, i) => '证明步骤 ' + (i + 1)).join('\r\n');
        }
      });
      DATA.sourceDrafts = { '书稿\\例子.MD': '草稿首行\n修改尚未保存 <标签>' };
      renderConversation();
    });
    const dialog = page.locator('#source-dialog');
    const selected = page.locator('#source-lines .selected .source-code');
    const status = page.locator('#status');
    const click = name => page.locator('#files').getByRole('button', { name, exact: true }).click();
    const close = () => page.locator('#close-source').click();
    assert.deepEqual(await page.locator('#files .file-link').allTextContents(), [
      'ledger-rng.md', './笔记\\证明.TeX:42–44', '例子.MD:2', '附录.tex', '甲/附录.tex:2—3', 'main.tex:5-7'
    ]);
    assert.equal(await page.locator('#files pre .file-link').count(), 0);
    await click('ledger-rng.md');
    assert(await dialog.isHidden());
    assert.match(await status.textContent(), /未找到.*ledger-rng\.md/);
    await page.evaluate(() => {
      DATA.sourceFiles['存档/ledger-rng.md'] = '存档副本';
      DATA.sourceFiles['LEDGER-RNG.MD'] = '项目根目录的说明';
      DATA.sourceDrafts['存档/ledger-rng.md'] = '存档草稿';
    });
    await click('ledger-rng.md');
    assert.deepEqual(await selected.allTextContents(), ['项目根目录的说明']);
    assert(await status.isHidden());
    await close();
    await click('附录.tex');
    assert.match(await status.textContent(), /同名.*相对路径/);
    assert(await dialog.isHidden());
    await click('甲/附录.tex:2—3');
    assert.deepEqual(await selected.allTextContents(), ['甲二', '甲三']);
    assert(await status.isHidden());
    await close();
    await click('例子.MD:2');
    assert.match(await page.locator('#source-kind').textContent(), /草稿.*只读/);
    assert.deepEqual(await selected.allTextContents(), ['修改尚未保存 <标签>']);
    assert.equal(await dialog.locator('textarea,input,[contenteditable="true"]').count(), 0);
    await close();
    await page.evaluate(() => { DATA.sourceDrafts['书稿\\例子.MD'] = ''; });
    await click('例子.MD:2');
    assert.equal((await selected.textContent()).trim(), '', '清空后的草稿不能回退到已保存版本');
    await close();
    assert.deepEqual(await page.evaluate(() => window.reads), [], '不可预先读取其他文件');
    await click('附录.tex');
    await page.evaluate(() => status('保留其他操作提示'));
    await click('./笔记\\证明.TeX:42–44');
    assert.deepEqual(await selected.allTextContents(), ['证明步骤 42', '证明步骤 43', '证明步骤 44']);
    await page.waitForFunction(() => {
      const line = document.getElementById('source-line-42').getBoundingClientRect();
      const view = document.getElementById('source-lines').getBoundingClientRect();
      return line.top >= view.top && line.bottom <= view.bottom;
    });
    assert.deepEqual(await page.evaluate(() => window.reads), ['proof']);
    assert.equal(await page.locator('#source-line-42 .source-code').evaluate(el =>
      el.getBoundingClientRect().left - document.querySelector('#source-line-41 .source-code').getBoundingClientRect().left), 0);
    assert.equal(await status.textContent(), '保留其他操作提示');
    await close();
    await click('main.tex:5-7');
    assert.deepEqual(await page.locator('#source-lines .selected .source-number').allTextContents(), ['5', '6', '7']);
    await close();
    assert.equal(await page.locator('#composer').inputValue(), '保留这条草稿');
    const table='| 方案 | 数据 |\n| --- | --- |\n| 甲 | 2 |';
    await page.evaluate(raw=>{ DATA.sourceFiles['LEDGER-RNG.MD']=raw; },table);
    await click('ledger-rng.md');
    await page.locator('#source-line-3 .source-code').click({button:'right'});
    await page.locator('#source-mark-table').click();
    if(await dialog.isVisible())await page.locator('#source-mark-menu [data-annotation-target]').first().click();
    await page.locator('#annotation-input').waitFor();
    assert.equal(await page.evaluate(()=>current().entries.at(-1).sources[0].text),table);
    assert.equal(await page.locator('#composer').inputValue(), '保留这条草稿');
    assert.deepEqual(errors, []);
    console.log('PASS: source links resolve relative paths, unique names and drafts, open read-only ranges and preserve unrelated status.');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
