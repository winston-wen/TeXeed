'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const fixture = require('../../tests/TeXeed.Mac.Tests/ai_footer_context_native/fixture.json');

(async () => {
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.TEXEED_BROWSER_PATH ? {executablePath: process.env.TEXEED_BROWSER_PATH} : {})
  });
  try {
    const page = await browser.newPage({viewport: {width: 620, height: 850}});
    page.setDefaultTimeout(6500);
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.evaluate(({turns, time, answerDelaySeconds}) => {
      const c = current();
      c.draft = '保留原稿';
      c.turns = turns.map(({id, prompt, answer}) => ({
        id, question: prompt, prompt, answer, segments: [], sentAt: time,
        answeredAt: new Date(Date.parse(time) + answerDelaySeconds * 1000).toISOString()
      }));
      renderConversation();
    }, fixture);

    const footer = page.locator('#context-citing .turn-footer');
    const popup = page.locator('#reply-footer-menu');
    const composer = page.locator('#composer');
    const reader = page.locator('#reader');
    const labels = ['整理这一轮', '请 AI 改这一轮', '编辑历史'];
    async function closePointerMenu(menu) {
      await menu.locator('button:visible:enabled').first().hover();
      await page.keyboard.press('Escape');
      assert.equal(await menu.isHidden(),true);
    }
    async function checkFocusHandoff(menu,source,fromPointer=false) {
      const focused = element=>element.evaluate(node=>document.activeElement===node);
      assert.equal(await focused(source),true);
      const enabled=menu.locator('button:visible:enabled');
      const count=await enabled.count();
      assert.ok(count>0);
      const highlighted=()=>enabled.evaluateAll(rows=>rows.flatMap((row,index)=>
        getComputedStyle(row).backgroundColor==='rgba(0, 0, 0, 0)'?[]:[index]));
      assert.deepEqual(await highlighted(),[]);
      if(fromPointer){
        await page.keyboard.press('Escape');
        assert.equal(await menu.isVisible(),true);
        assert.equal(await focused(source),true);
        assert.deepEqual(await highlighted(),[]);
      }
      await enabled.first().hover();
      assert.equal(await focused(enabled.first()),true);
      assert.deepEqual(await highlighted(),[0]);
      let index=0;
      for (const [key,distance] of [['ArrowDown',1],['Tab',1],['Shift+Tab',-1]]) {
        await page.keyboard.press(key);
        index=(index+distance+count)%count;
        assert.equal(await focused(enabled.nth(index)),true);
        assert.deepEqual(await highlighted(),[index]);
      }
      await page.keyboard.press('Escape');
      assert.equal(await menu.isHidden(),true);
      assert.equal(await focused(source),true);
    }
    for (const [width, height] of fixture.windowTargetsDIP) {
      await page.setViewportSize({width, height});
      await footer.evaluate(element => element.scrollIntoView({block: 'center', inline: 'nearest'}));
      await page.waitForTimeout(260);
      const locations = await footer.evaluate(el => {
        const box = el.getBoundingClientRect();
        const stamp = el.querySelector('time').getBoundingClientRect();
        return [
          [stamp.left + stamp.width / 2, stamp.top + stamp.height / 2],
          [box.left + box.width * 0.8, stamp.top + stamp.height / 2],
          [box.left + 40, stamp.bottom + 4],
          [box.left + box.width * 0.6, box.bottom - 0.5]
        ];
      });
      await page.evaluate(() => {
        const paragraph = document.querySelector('#context-citing .answer p');
        const range = document.createRange();
        range.setStart(paragraph.firstChild, 1);
        range.setEnd(paragraph.firstChild, 5);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
      });
      for (const [x, y] of locations) {
        assert.equal(await footer.evaluate((element, point) =>
          document.elementFromPoint(...point)?.closest('.turn-footer') === element, [x, y]), true);
        await page.mouse.move(x, y);
        await page.mouse.down({button: 'right'});
        assert.equal(await popup.isHidden(), true);
        await page.mouse.up({button: 'right'});
        assert.deepEqual(await popup.locator('button:visible').allTextContents(), labels);
        assert.equal(await page.evaluate(() => getSelection().toString()), '收到引用');
        await closePointerMenu(popup);
      }
      await composer.focus();
      await composer.evaluate(el => el.setSelectionRange(0, 2));
      for (const [index,[x,y]] of locations.entries()) {
        await page.mouse.move(x,y);
        await page.mouse.down({button:'right'});
        assert.equal(await popup.isHidden(),true);
        assert.deepEqual(await composer.evaluate(el=>[document.activeElement===el,el.selectionStart,el.selectionEnd]),[true,0,2]);
        await page.mouse.up({button:'right'});
        assert.deepEqual(await popup.locator('button:visible').allTextContents(),labels);
        if(index===0)await checkFocusHandoff(popup,composer,true);
        else await closePointerMenu(popup);
        assert.deepEqual(await composer.evaluate(el=>[document.activeElement===el,el.selectionStart,el.selectionEnd]),[true,0,2]);
      }
      await footer.focus();
      await page.keyboard.press('Shift+F10');
      assert.deepEqual(await popup.locator('button:visible').allTextContents(), labels);
      await checkFocusHandoff(popup,footer);
      await page.locator('#context-citing .answer p').click({button: 'right'});
      assert.equal(await popup.isHidden(), true);
      assert.equal(await page.locator('#revise-here').textContent(), '整理这一段');
      await checkFocusHandoff(page.locator('#answer-menu'),reader,true);
    }
    const question=page.locator('#context-citing .question-text');
    await reader.focus();
    const questionPoint=await question.evaluate(node=>{
      const nodes=document.createTreeWalker(node,NodeFilter.SHOW_TEXT);
      for(let text=nodes.nextNode();text;text=nodes.nextNode()){
        const start=text.nodeValue.indexOf('复核这段');
        if(start<0)continue;
        const range=document.createRange(),selection=getSelection();
        range.setStart(text,start);range.setEnd(text,start+4);
        selection.removeAllRanges();selection.addRange(range);
        const rect=range.getBoundingClientRect();
        return [rect.x+rect.width/2,rect.y+rect.height/2];
      }
    });
    const questionSelection=await page.evaluate(()=>getSelection().toString());
    assert.equal(questionSelection,'复核这段');
    await composer.focus();
    await page.mouse.move(...questionPoint);
    await page.mouse.down({button:'right'});
    assert.equal(await reader.evaluate(el=>document.activeElement===el),true);
    assert.equal(await page.locator('#question-citation-menu').isHidden(),true);
    assert.equal(await page.evaluate(()=>getSelection().toString()),questionSelection);
    await page.mouse.up({button:'right'});
    await checkFocusHandoff(page.locator('#question-citation-menu'),reader);
    assert.equal(await page.evaluate(()=>getSelection().toString()),questionSelection);
    const editMenu = page.locator('#composer-edit-menu');
    const points = await composer.evaluate(el => {
      const box = el.getBoundingClientRect(), css = getComputedStyle(el);
      const y = box.top + parseFloat(css.paddingTop) + parseFloat(css.lineHeight) / 2;
      return [1,3].map(offset => {
        for (let x = Math.ceil(box.left + parseFloat(css.paddingLeft)); x < box.right; x++) {
          const cursor = document.caretPositionFromPoint(x,y);
          if (cursor?.offsetNode === el && cursor.offset === offset && x >= cursor.getClientRect().x) return [x,y];
        }
      });
    });
    async function composerState() {
      return composer.evaluate(el => [document.activeElement === el, el.selectionStart, el.selectionEnd, el.value]);
    }
    for (const [fromReader,start,end,point,targetStart,targetEnd] of [
      [false,0,2,points[0],0,2],[false,0,2,points[1],3,3],[false,3,3,points[0],1,1],[true,3,3,points[0],1,1]
    ]) {
      await (fromReader?page.locator('#reader'):composer).focus();
      await composer.evaluate((el,[a,b])=>el.setSelectionRange(a,b),[start,end]);
      await page.mouse.move(...point);
      await page.mouse.down({button:'right'});
      assert.equal(await editMenu.isHidden(),true);
      assert.deepEqual(await composerState(),[true,start,end,'保留原稿']);
      await page.mouse.up({button:'right'});
      assert.deepEqual(await editMenu.getByRole('menuitem').allTextContents(),['剪切(T)','复制(C)','粘贴(P)']);
      assert.deepEqual(await editMenu.locator('button').evaluateAll(rows=>rows.slice(0,2).map(row=>row.disabled)),
        Array(2).fill(targetStart===targetEnd));
      assert.deepEqual(await composerState(),[true,targetStart,targetEnd,'保留原稿']);
      assert.deepEqual(await editMenu.evaluate(el=>{
        const outer=el.getBoundingClientRect(),row=el.firstElementChild.getBoundingClientRect();
        return [outer.width,outer.height,row.x-outer.x,row.y-outer.y,row.width,row.height].map(value=>Math.round(value*100)/100);
      }),[170.33,72,4,3,162.33,22]);
      if(!fromReader&&targetEnd>targetStart)await checkFocusHandoff(editMenu,composer,true);
      else await closePointerMenu(editMenu);
      assert.deepEqual(await composerState(),[true,targetStart,targetEnd,'保留原稿']);
    }
    for(const [key,value] of [['Tab','\t原稿'],['Shift+Tab','\t原稿'],['Enter','\n原稿']]){
      await composer.fill('保留原稿');
      await composer.evaluate(el=>el.setSelectionRange(0,2));
      await page.mouse.click(...points[0],{button:'right'});
      await page.keyboard.press(key);
      assert.equal(await editMenu.isVisible(),true);
      assert.equal(await composer.inputValue(),value);
      assert.equal(await composer.evaluate(el=>document.activeElement===el),true);
      await closePointerMenu(editMenu);
    }
    await composer.fill('保留原稿');
    for (const key of ['Shift+F10','ContextMenu']) {
      await page.keyboard.press(key);
      assert.equal(await editMenu.isVisible(),true);
      await page.keyboard.press('Escape');
    }
    const scopes=[
      ['#context-origin .question-text','引文来源',true],
      ['#context-origin .answer','观察记录',false],
      ['#context-citing .question-text','复核这段',true],
      ['#context-citing .answer','收到引用',false]
    ];
    async function pointInScope(selector,phrase,select=false) {
      const scope=page.locator(selector);
      await scope.scrollIntoViewIfNeeded();
      return scope.evaluate((node,[word,shouldSelect])=>{
        const nodes=document.createTreeWalker(node,NodeFilter.SHOW_TEXT);
        for(let text=nodes.nextNode();text;text=nodes.nextNode()){
          const start=text.nodeValue.indexOf(word);
          if(start<0)continue;
          const range=document.createRange();
          range.setStart(text,start);range.setEnd(text,start+word.length);
          if(shouldSelect){
            const selection=getSelection();selection.removeAllRanges();selection.addRange(range);
          }
          const rect=range.getClientRects()[0];
          return [rect.x+rect.width/2,rect.y+rect.height/2];
        }
      },[phrase,select]);
    }
    await reader.focus();
    for(const [scope,phrase] of scopes){
      assert.ok(await pointInScope(scope,phrase,true));
      await page.evaluate(()=>new Promise(requestAnimationFrame));
    }
    await composer.focus();
    async function menuSelection(scope,hit,expected,isQuestion){
      await page.mouse.click(...await pointInScope(scope,hit),{button:'right'});
      const menu=page.locator(isQuestion?'#question-citation-menu':'#answer-menu');
      assert.equal(await menu.isVisible(),true);
      assert.equal(await page.evaluate(()=>getSelection().toString()),expected);
      assert.equal(await menu.getByRole('menuitem',{name:isQuestion?'复制':'复制所选',exact:true}).isEnabled(),!!expected);
      assert.equal(await menu.getByRole('menuitem',{name:isQuestion?'为所选内容添加标签':'添加标签',exact:true}).isEnabled(),!!expected);
      await closePointerMenu(menu);
    }
    for(const [scope,phrase,isQuestion] of scopes)await menuSelection(scope,phrase,phrase,isQuestion);
    await menuSelection(scopes[0][0],'这是','引文来源',true);
    await menuSelection(scopes[1][0],'来源后记','',false);
    await menuSelection(scopes[2][0],'复核这段','复核这段',true);
    await menuSelection(scopes[3][0],'收到引用','收到引用',false);
    await footer.locator('time').click({button: 'right'});
    await popup.getByRole('menuitem', {name: '整理这一轮'}).click();
    await page.locator('#context-citing .revision-editor').waitFor();
    assert.equal(await page.locator('#composer').inputValue(), '保留原稿');
    console.log('PASS reply footer native-style hit scope, keyboard, separate revision menu and unchanged draft');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
