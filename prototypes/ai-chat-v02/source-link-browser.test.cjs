'use strict';
const assert = require('node:assert/strict');
const { resolve } = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true, ...(process.env.TEXEED_BROWSER_PATH
    ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const page = await browser.newPage({ viewport: { width: 900, height: 760 } });
    await page.goto(pathToFileURL(resolve(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(() => {
      const body = '<p>正文参见 <code>main.tex</code>。</p>' +
        '<table><thead><tr><th>类别</th><th>内容</th></tr></thead><tbody>' +
        '<tr><td>反引号</td><td><code>main.tex:17</code></td></tr>' +
        '<tr><td>裸文字</td><td>main.tex:17</td></tr>' +
        '<tr><td>相对路径</td><td><code>sections\\intro.md:17—20</code></td></tr></tbody></table>';
      const sample = { id: 'source-link-fixture', question: '读当前项目', answer: '源码示例', answerHtml: body };
      BUNDLED_TURNS.push(sample);
      DATA.sourceFiles['main.tex'] = Array.from({ length: 25 }, (_, i) => 'TeX 第' + (i + 1) + '行').join('\n');
      DATA.sourceFiles['sections/intro.md'] = Array.from({ length: 25 }, (_, i) => 'Markdown 第' + (i + 1) + '行').join('\n');
      current().turns = [sample];
      current().draft = '保留这份草稿';
      renderConversation();
    });
    const opened = page.locator('.source-preview-window[open]');
    const row = opened.locator('.source-line.selected');
    const visibleLinks = page.locator('.answer .file-link');
    assert.deepEqual(await visibleLinks.allTextContents(), ['main.tex','main.tex:17','sections\\intro.md:17—20']);
    assert.deepEqual(await visibleLinks.first().evaluate(async node => {
      const faces = await document.fonts.load('14px "TeXeed Cascadia Mono"', node.textContent);
      return [getComputedStyle(node).fontFamily.includes('TeXeed Cascadia Mono'),
        faces.some(face => face.status === 'loaded'), getComputedStyle(node).paddingLeft];
    }), [true, true, '0px']);
    await visibleLinks.first().click();
    assert.equal(await opened.isVisible(), true);
    assert.equal(await opened.evaluate(node=>document.activeElement===node),true);
    assert.equal(await row.count(), 0, 'Opening without a line must not select a line.');
    await page.keyboard.press('Tab');
    assert.equal(await opened.locator('.source-preview-scroll').evaluate(node=>document.activeElement===node),true);
    await page.keyboard.press('Escape');
    assert.equal(await opened.count(),1,'Esc is not a close command for this modeless preview.');
    await opened.getByRole('button',{name:'关闭',exact:true}).click();
    await visibleLinks.nth(1).click();
    assert.equal(await opened.locator('header h2').textContent(), '当前项目源码 · main.tex:17');
    assert.equal(await row.count(), 1);
    assert.equal(await row.locator('.source-code').textContent(), 'TeX 第17行');
    await visibleLinks.nth(2).evaluate(link=>link.click());
    assert.equal(await opened.count(),2,'Source previews remain open independently.');
    assert.equal(await opened.last().locator('.source-line.selected .source-code').textContent(), 'Markdown 第17行');
    assert.equal(await opened.last().locator('input,textarea,[contenteditable=true]').count(), 0);
    await opened.last().getByRole('button',{name:'关闭',exact:true}).click();
    assert.equal(await opened.count(),1);
    await opened.getByRole('button',{name:'关闭',exact:true}).click();
    assert.equal(await page.locator('#composer').inputValue(), '保留这份草稿');
    const table = '| 甲 | 乙 |\n| --- | --- |\n| 1 | 2 |';
    await page.evaluate(text=>{
      openTabs=[current().id];
      DATA.sourceFiles['sections/intro.md'] = text;
    },table);
    await visibleLinks.nth(2).evaluate(link=>link.click());
    await opened.locator('.source-code').last().click({button:'right'});
    await opened.getByText('AI 圈点整表',{exact:true}).click({timeout:3000});
    assert.deepEqual(await page.evaluate(()=>current().entries.at(-1).sources),[{path:'sections/intro.md',text:table}]);
    assert.equal(await page.locator('#composer').inputValue(), '保留这份草稿');
    console.log('PASS current-project code links, ordinary table text, exact source line, readonly snapshot, retained draft');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
