'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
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
    await page.evaluate(()=>newConversation());
    await page.locator('#composer').fill('用两条公式说明结论。');
    await page.locator('#send').click();
    assert.equal(await page.evaluate(()=>current().turns.length),1,await page.locator('#status').textContent());
    const instructions=await page.evaluate(()=>current().turns.at(-1).request.displayInstructions);
    assert.ok(instructions.includes('如公式 \\eqref{eq:receiver-w} 所示'));
    assert.ok(instructions.includes('公式 \\eqref{eq:first}、\\eqref{eq:second} 说明了……'));
    await page.locator('#stop').click();
    await page.evaluate(()=>newConversation());
    await page.evaluate(() => {
      const filler = Array.from({ length: 20 }, (_, n) => '讨论的第 ' + (n + 1) + ' 段。').join('\n\n');
      const source = [
        '# 参数', '$$z=x+y\\label{eq:sum}$$',
        '## 双方的计算',
        "$$\\begin{aligned}w_x&=(\\boldsymbol b'_x)^\\top(\\boldsymbol r\\bmod p)+h_1,\\\\w'&=\\boldsymbol b^\\top(\\boldsymbol u\\bmod p)+h_1.\\end{aligned}\\tag{17}\\label{eq:receiver-w}$$",
        '## 另一节', '保持折叠。', '# 接收方', filler,
        "接收方利用私有的 $\\boldsymbol u$ 和收到的 $\\boldsymbol b$ 算出 $w'$，如公式 \\eqref{eq:receiver-w} 所示。",
        '单行定义见公式 \\eqref{eq:sum}。普通编号为 \\ref{eq:sum}。',
        '公式 \\eqref{eq:sum}、\\eqref{eq:receiver-w} 说明了接收方的计算依据。',
        '未定义的 \\eqref{missing} 和代码 ' + String.fromCharCode(96) + '\\eqref{eq:sum}' + String.fromCharCode(96),
        filler
      ].join('\n\n');
      current().turns = [{id:'case', question:'怎样算出接收方的量？', answer:source, sections:{'case-p0':true,'case-p2':true,'case-p4':true}}];
      current().draft = '保留草稿';
      renderConversation();
    });
    await page.evaluate(() => document.fonts.ready);
    const links = page.locator('#case .equation-ref');
    assert.deepEqual(await links.allTextContents(), ['(17)', '(1)', '1', '(1)', '(17)', '(missing ?)']);
    async function place(link) {
      await link.evaluate(el => el.scrollIntoView({ block: 'center' }));
      await page.waitForTimeout(130);
    }
    async function position(link) {
      return link.evaluate(el => [el.getBoundingClientRect().top, document.getElementById('reader').scrollTop]);
    }
    function numberStyle(node) {
      const s=getComputedStyle(node);return [s.fontFamily,s.fontSize,s.fontWeight,s.fontStyle,s.color];
    }
    async function waitForTarget(id) {
      await page.waitForFunction(id => {
        const box=document.getElementById(id).getBoundingClientRect(), reader=document.getElementById('reader').getBoundingClientRect();
        return box.height && box.top>=reader.top-.65 && box.bottom<=reader.bottom+.65;
      }, id);
    }
    for (const [index, id] of [[0,'case-eq-2'], [1,'case-eq-1']]) {
      const link = links.nth(index);
      await place(link);
      const before = await position(link);
      const folds = await page.evaluate(() => ({...current().turns[0].sections}));
      await link.click();
      const popup = page.locator('#equation-preview');
      await popup.waitFor();
      assert.equal(await popup.locator('.katex').count(), 1);
      assert.equal(await popup.locator('.render-fallback').count(), 0);
      assert.equal(await popup.locator('.equation-number').textContent(), index ? '(1)' : '(17)');
      const displayed=await page.locator('#'+id+' .equation-number').evaluate(numberStyle);
      assert.match(displayed[0],/Times New Roman/);
      assert.equal(displayed[1],'13px');
      assert.deepEqual(await popup.locator('.equation-number').evaluate(numberStyle),displayed);
      assert.ok(await link.evaluate(element => getComputedStyle(element).fontSize === getComputedStyle(element.parentElement).fontSize));
      assert.match(await popup.locator('.math').getAttribute('data-tex'), index ? /z=x\+y/ : /w_x.*w'/s);
      if (!index) {
        const out = process.env.TEXEED_EQREF_SCREENSHOT;
        if (out) { fs.mkdirSync(path.dirname(out), {recursive:true}); await page.screenshot({path:out}); }
      }
      await page.waitForTimeout(200);
      assert.deepEqual(await position(link), before);
      assert.deepEqual(await page.evaluate(() => current().turns[0].sections), folds);
      await page.keyboard.press('Escape');
      assert.equal(await popup.count(), 0);
      await link.dblclick();
      await waitForTarget(id);
      assert.equal(await popup.count(), 0);
      assert.equal(await page.evaluate(() => current().turns[0].sections['case-p4']), true);
    }
    const missing=links.nth(5);
    await place(missing);
    const missingBox=page.locator('#equation-preview');
    await missing.click();
    assert.equal(await missingBox.textContent(),'未找到引用的公式');
    const missingMetrics=await missingBox.evaluate(p=>{
      const r=p.getBoundingClientRect(),s=getComputedStyle(p);
      return {width:r.width,height:r.height,border:s.borderTopWidth,padding:s.padding,gap:s.gap};
    });
    assert.ok(Math.abs(missingMetrics.height-41.4)<.05);
    assert.deepEqual({...missingMetrics,height:41.4},{width:170,height:41.4,border:'1px',padding:'8px 12px',gap:'12px'});
    await missing.click();
    assert.equal(await missingBox.count(),1,'Clicking the same reference again does not toggle it');
    await missing.focus();
    await page.keyboard.press('Control+Enter');
    assert.equal(await missingBox.count(),1,'Missing jump keeps the diagnostic open');
    assert.equal(await missing.evaluate(el=>document.activeElement===el),true);
    await page.keyboard.press('Escape');
    assert.equal(await missingBox.count(),0);
    assert.equal(await missing.evaluate(el=>document.activeElement===el),true);
    await place(links.nth(0));
    await links.nth(0).focus();
    await page.keyboard.press('Enter');
    await page.locator('#equation-preview').waitFor();
    await page.keyboard.press('Control+Enter');
    await waitForTarget('case-eq-2');
    await place(links.nth(2));
    await links.nth(2).click();
    await waitForTarget('case-eq-1');
    assert.equal(await page.locator('#equation-preview').count(), 0);
    await place(links.nth(3));
    const adjacentPosition=await position(links.nth(3));
    for(const [index,number,formula] of [[3,'(1)',/z=x\+y/],[4,'(17)',/w_x.*w'/s]]){
      await links.nth(index).click();
      const popup=page.locator('#equation-preview');
      assert.equal(await popup.count(),1);
      assert.equal(await popup.locator('.equation-number').textContent(),number);
      assert.match(await popup.locator('.math').getAttribute('data-tex'),formula);
      assert.deepEqual(await position(links.nth(3)),adjacentPosition);
    }
    await page.keyboard.press('Escape');
    assert.equal(await page.locator('#composer').inputValue(), '保留草稿');
    await page.setViewportSize({width:440,height:740});
    await page.evaluate(()=>{
      const wide=Array.from({length:36},(_,n)=>'a_{'+n+'}').join('+');
      current().turns=[{id:'wide',question:'长式',answer:'$$w='+wide+'$$\n\n按公式 \\eqref{eq-1} 计算。'}];
      renderConversation();
    });
    await page.locator('#wide .equation-ref').click();
    const wideBox=await page.locator('#equation-preview').evaluate(p=>{
      const b=p.getBoundingClientRect(),body=p.querySelector('.equation-preview-body');
      body.scrollLeft=body.scrollWidth;
      return {inside:b.left>=0&&b.right<=innerWidth&&b.top>=0&&b.bottom<=innerHeight,local:body.scrollLeft};
    });
    assert.equal(wideBox.inside,true);
    assert.ok(wideBox.local>0,'Wide formula must scroll inside its preview');
    await page.keyboard.press('Escape');
    await page.evaluate(()=>{
      const sample=BUNDLED_TURNS.find(turn=>turn.answerHtml.includes('class="equation"'));
      const saved={...sample,id:'bundled',question:'已有公式'};
      saved.answerHtml+='<section class="passage" id="bundled-ref"><div class="passage-body"><p>如公式 \\eqref{eq-1} 所示。</p></div></section>';
      current().turns=[saved];renderConversation();
    });
    const bundledLink=page.locator('#bundled-ref .equation-ref');
    await bundledLink.click();
    const ids=await page.locator('#equation-preview svg').evaluate(svg=>[...svg.querySelectorAll('use')].every(use=>{
      const href=use.getAttribute('href')||use.getAttribute('xlink:href');
      return href?.startsWith('#')&&svg.contains(document.getElementById(href.slice(1)));
    }));
    assert.ok(ids,'Bundled SVG glyph definitions should resolve inside the popup');
    await page.evaluate(() => {
      const c = current();
      c.turns = [
        {id:'target',question:'推导',collapsed:true,foldGroup:'pair',sections:{'target-p0':true,'target-p3':true},
          answer:'# 定义\n\n$$a=b\\label{eq:a}$$\n\n$$\\begin{aligned}u&=x\\\\v&=y\\end{aligned}\\tag{17}\\label{eq:pair}$$\n\n# 附录\n\n补充。'},
        {id:'neighbor',question:'旁例',answer:'$$w=0\\label{eq:a}$$',collapsed:true,foldGroup:'pair'},
        {id:'source',question:'两式说明了什么？',answer:'见公式 \\eqref{1:eq:a}、\\eqref{1:eq:pair}。不存在的 \\eqref{4:eq:a} 和未指定轮次的 \\eqref{eq:a}。'},
      ];
      c.draft='跨轮阅读时的草稿'; renderConversation(); persist();
    });
    const cross = page.locator('#source .equation-ref');
    assert.deepEqual(await cross.allTextContents(), ['(1:1)','(1:17)','(4:eq:a ?)','(eq:a ?)']);
    for (const [i,tex] of [[0,/a=b/],[1,/begin\{aligned\}.*v&=y/]]) {
      const link=cross.nth(i);
      await place(link);
      const before=await position(link);
      await link.click();
      const previewNumber=await page.locator('#equation-preview .equation-number').evaluate(numberStyle);
      assert.match(await page.locator('#equation-preview .math').getAttribute('data-tex'),tex);
      assert.equal(await page.locator('#equation-preview .katex').count(),1);
      assert.equal(await page.locator('#target .answer').count(),0);
      assert.deepEqual(await position(link),before);
      await page.keyboard.press('Escape');
      await link.dblclick();
      await waitForTarget('target-eq-'+(i+1));
      assert.deepEqual(await page.locator('#target-eq-'+(i+1)+' .equation-number').evaluate(numberStyle),previewNumber);
      assert.equal(await page.evaluate(()=>current().turns[0].sections['target-p3']),true);
      assert.equal(await page.locator('#neighbor .answer').count(),0);
      await page.evaluate(()=>{
        for(const t of current().turns.slice(0,2)){t.collapsed=true;t.foldGroup='pair';}
        renderTurns();
      });
    }
    await page.evaluate(()=>{
      const [t,,s]=current().turns;
      t.readingRevisions=[{id:'new-order',author:'用户',rows:[
        {id:'one',level:0,parts:[{ref:'block:target-p2'}]},
        {id:'two',level:0,parts:[{ref:'block:target-p1'}]},
      ]}];
      s.answer+='\n\n$$q=r\\label{eq:q}$$\n\n公式 \\eqref{3:eq:q}。';
      delete s.answerHtml;
      renderTurns();persist();
    });
    await page.reload();
    assert.deepEqual(await cross.allTextContents(),['(1:2)','(1:17)','(4:eq:a ?)','(eq:a ?)','(1)']);
    assert.equal(await page.locator('#composer').inputValue(),'跨轮阅读时的草稿');
    await page.setViewportSize({width:920,height:760});
    for(const keyboard of [false,true]){
      await page.evaluate(()=>{
        newConversation();
        const filler=Array.from({length:36},(_,n)=>'中间段 '+(n+1)+'。').join('\n\n');
        const wide=Array.from({length:64},(_,n)=>'a_{'+n+'}').join('+');
        current().turns=[
          {id:'edit-origin',question:'推导',answer:'已保存青石。\n\n$$w='+wide+'\\label{eq:wide}$$\n\n$$v='+wide+'\\label{eq:neighbor}$$\n\n'+filler},
          {id:'edit-neighbor',question:'旁例',answer:'已保存白鹭。'},
          {id:'edit-source',question:'依据是什么？',answer:'保留这段选区。见公式 \\eqref{1:eq:wide}。'},
        ];
        current().draft='保留未发送文字';
        renderConversation();persist();
      });
      const rails=page.locator('#edit-origin .equation > .math');
      const positions=await rails.evaluateAll(nodes=>nodes.map((node,i)=>{
        node.scrollLeft=[205,119][i];
        return node.scrollLeft;
      }));
      assert.deepEqual(positions,[205,119]);
      await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
      async function addDraft(id,text){
        const footer=page.locator('#'+id+' .turn-footer');
        await footer.click({button:'right'});
        await page.getByRole('menuitem',{name:'整理这一轮',exact:true}).click();
        const words=page.locator('#'+id+' .revision-editor .words').first();
        await words.click();
        await words.evaluate(node=>getSelection().collapse(node,node.childNodes.length));
        await page.keyboard.insertText(text);
      }
      await addDraft('edit-origin','青石草稿。');
      await addDraft('edit-neighbor','白鹭草稿。');
      const originEditor=page.locator('#edit-origin .revision-editor');
      const neighborEditor=page.locator('#edit-neighbor .revision-editor');
      const neighbor=await neighborEditor.elementHandle();
      const link=page.locator('#edit-source .equation-ref');
      await place(link);
      if(keyboard)await link.focus();
      else await page.locator('#reader').focus();
      await link.evaluate(node=>getSelection().setBaseAndExtent(node.previousSibling,0,node.previousSibling,7));
      const prior=await page.evaluate(()=>getSelection().toString());
      assert.equal(prior,'保留这段选区。');
      const before=await position(link);
      if(keyboard)await page.keyboard.press('Enter');
      else await link.click();
      await page.locator('#equation-preview').waitFor();
      assert.equal(await originEditor.count(),1);
      assert.equal(await neighborEditor.count(),1);
      assert.deepEqual(await position(link),before);
      if(keyboard)await page.keyboard.press('Control+Enter');
      else await link.dblclick();
      await waitForTarget('edit-origin-eq-1');
      assert.equal(await page.locator('#equation-preview').count(),0);
      assert.equal(await originEditor.count(),0);
      assert.deepEqual(await rails.evaluateAll(nodes=>nodes.map(node=>node.scrollLeft)),positions);
      assert.equal(await neighborEditor.evaluate((node,old)=>node===old,neighbor),true);
      const result=await page.evaluate(()=>{
        const reader=document.getElementById('reader'),target=document.getElementById('edit-origin-eq-1');
        const disk=JSON.parse(localStorage.getItem(JSON.parse(localStorage.getItem(KEY)).conversations.find(c=>c.id===current().id).bodyKey));
        return {
          y:target.getBoundingClientRect().top-reader.getBoundingClientRect().top,
          selection:getSelection().toString(),
          focus:document.activeElement.className,
          drafts:disk.turns.slice(0,2).map(t=>JSON.stringify(t.readingRevisionDraft)),
          published:disk.turns.slice(0,2).map(t=>[t.answer.slice(0,6),t.readingRevisions?.length||0]),
        };
      });
      assert.ok(Math.abs(result.y-24)<1,result.y);
      assert.equal(result.selection,prior);
      assert.match(result.focus,keyboard?/^equation-ref\b/:/^answer\b/);
      assert.match(result.drafts[0],/青石草稿/);
      assert.match(result.drafts[1],/白鹭草稿/);
      assert.deepEqual(result.published,[['已保存青石。',0],['已保存白鹭。',0]]);
      assert.equal(await page.locator('#composer').inputValue(),'保留未发送文字');
    }
    for(const table of [false,true]){
      await page.evaluate(table=>{
        newConversation();
        const body='保留普通正文选区，见公式 \\eqref{1:eq:sample}。';
        current().turns=[
          {id:'focus-target',question:'公式如何使用？',answer:'$$w=x+y\\label{eq:sample}$$'},
          {id:'focus-reference',question:'验证按键',answer:table?'| 题注 | 说明 |\n| --- | --- |\n| 字样 | '+body+' |':body},
        ];
        renderConversation();
      },table);
      const article=page.locator('#focus-reference');
      const answer=article.locator('.answer'),link=answer.locator('.equation-ref');
      const tableView=answer.locator('.table-wrap table');
      const source=table?tableView:answer;
      const popup=page.locator('#equation-preview');
      const hasFocus=locator=>locator.evaluate(node=>document.activeElement===node);
      await place(link);
      await link.evaluate(el=>getSelection().setBaseAndExtent(el.previousSibling,0,el.previousSibling,8));
      await link.click();
      assert.equal(await hasFocus(source),true);
      assert.equal(await link.evaluate(el=>el.tabIndex),-1);
      await page.keyboard.press('Control+Enter');
      assert.equal(await popup.count(),1);
      await page.keyboard.press('Tab');
      assert.equal(await hasFocus(article.locator('.turn-footer')),true);
      await page.keyboard.press('Tab');
      assert.equal(await hasFocus(page.locator('#composer')),true);
      await place(link);
      await link.evaluate(el=>getSelection().setBaseAndExtent(el.previousSibling,0,el.previousSibling,8));
      await link.click();
      await page.keyboard.press('Shift+Tab');
      if(table){
        assert.equal(await hasFocus(answer),true);
        await page.keyboard.press('Shift+Tab');
      }
      assert.equal(await hasFocus(article.locator('.sent-time')),true);
      assert.equal(await page.evaluate(()=>getSelection().toString()),'保留普通正文选区');
    }
    assert.deepEqual(errors, []);
    console.log('PASS: single and multiline formula previews preserve viewport, folds and draft; double click, direct ref and keyboard reach the target.');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode=1; });
