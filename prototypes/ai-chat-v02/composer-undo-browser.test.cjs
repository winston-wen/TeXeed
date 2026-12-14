'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  const undo = process.platform === 'darwin' ? 'Meta+z' : 'Control+z';
  const redo = process.platform === 'darwin' ? 'Meta+Shift+z' : 'Control+Shift+z';
  const selectAll = process.platform === 'darwin' ? 'Meta+a' : 'Control+a';
  const fixture = name => pathToFileURL(path.join(__dirname, name)).href + '?test=1';
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 } });
    page.setDefaultTimeout(3500);
    const errors = [];
    page.on('pageerror', error => errors.push(error.message));
    const composer = page.locator('#composer');

    async function append(text) {
      await composer.focus();
      await page.keyboard.press('End');
      await page.keyboard.type(text);
    }

    async function erase() {
      await page.keyboard.press(selectAll);
      await page.keyboard.press('Backspace');
      assert.equal(await composer.inputValue(), '');
      await page.keyboard.press(undo);
      assert.equal(await composer.inputValue(), 'ab');
      await page.keyboard.press(redo);
      assert.equal(await composer.inputValue(), '');
    }

    await page.goto(fixture('index.html'));
    await page.evaluate(() => {
      state.conversations = [
        { id: 'left', title: '左栏会话', draft: '左栏原稿', turns: [], entries: [], next: 1 },
        { id: 'right', title: '另一会话', draft: '左栏原稿ab', turns: [], entries: [], next: 1 }
      ];
      state.active = 'left';
      state.reviewPinnedTurns = [];
      state.reviewTemporaryTurns = [];
      renderConversation();
      persist();
    });
    await page.setViewportSize({width:560,height:727});
    await append('x');
    await composer.press('Control+z');
    assert.equal(await composer.inputValue(),'左栏原稿');
    await composer.press('Control+y');
    assert.equal(await composer.inputValue(),'左栏原稿x');
    await composer.press('Control+a');
    assert.deepEqual(await composer.evaluate(t=>[t.selectionStart,t.selectionEnd]),[0,5]);
    await composer.fill(Array.from({length:12},(_,i)=>'第'+String(i+1).padStart(2,'0')+'行 abc').join('\n'));
    await composer.evaluate(t=>{t.scrollTop=t.scrollHeight;});
    async function checkKey(key,start,end,top){
      await composer.press(key);
      const actual=await composer.evaluate(async t=>{
        await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
        return [t.selectionStart,t.selectionEnd,t.scrollTop,t===document.activeElement];
      });
      assert.deepEqual(actual,[start,end,top,true],key);
    }
    await checkKey('Home',99,99,180);
    await checkKey('Shift+End',99,107,180);
    await checkKey('Control+Home',0,0,1);
    await checkKey('Control+Shift+End',0,107,180);
    await checkKey('ArrowLeft',0,0,0);
    await checkKey('Control+End',107,107,180);
    await checkKey('Control+a',0,107,180);
    await checkKey('ArrowRight',107,107,180);
    for(const height of [60,70]){
      await page.evaluate(h=>resizeComposer(h+21),height);
      const bottom=240-height;
      await checkKey('Control+Home',0,0,1);
      await checkKey('PageUp',0,0,0);
      await checkKey('PageDown',27,27,height===70?61:60);
      await checkKey('Shift+PageDown',27,54,height===70?121:120);
      await checkKey('Control+Shift+Home',0,27,1);
      await checkKey('Control+End',107,107,bottom);
      await checkKey('PageUp',80,80,bottom-60);
      await checkKey('Shift+PageUp',53,80,bottom-120);
      await checkKey('Control+Shift+End',80,107,bottom);
      await checkKey('PageDown',107,107,bottom);
    }
    await page.evaluate(()=>resizeComposer(81));
    await composer.fill('0123456789'.repeat(16));
    await checkKey('Home',116,116,0);
    await checkKey('Shift+End',116,160,0);
    assert.equal(await page.evaluate(()=>state.conversations[1].draft),'左栏原稿ab');
    for(const n of [320,160]){
      await composer.fill('0123456789'.repeat(n/10));
      for(let width=560;width<=568;width++){
        await page.setViewportSize({width,height:727});
        await composer.press('Control+Home');
        await checkKey('Shift+End',0,Math.floor((width-(n===160?120:134))/7.5),n===320?1:0);
      }
    }
    await page.setViewportSize({width:560,height:727});
    const words=require('../../tests/performance-baselines/macos-ai-composer-words-20261214/words.json');
    const paragraphs=require('../../tests/performance-baselines/macos-ai-composer-paragraphs-20261214/words.json');
    for(const {name,text,start,length,keys,expected,offsets,initialY} of [...words,...paragraphs]){
      if(name==='empty')await page.evaluate(()=>resizeComposer(81));
      if(name==='scrollTall')await page.evaluate(()=>resizeComposer(121));
      await composer.fill(text);
      await composer.evaluate((t,[a,b])=>t.setSelectionRange(a,b,'forward'),[start,start+length]);
      if(initialY!=null)await composer.evaluate((t,y)=>{t.scrollTop=y;},initialY);
      for(const [i,key] of keys.entries()){
        const code=key==='Undo'?'z':key.replace(/Left|Right|Up|Down/,'Arrow$&');
        await composer.press('Control+'+code);
        const actual=await composer.evaluate(t=>[t.selectionStart,t.selectionEnd-t.selectionStart,t.value]);
        const [location,count,content=text]=expected[i];
        if(location!==null)assert.deepEqual(actual.slice(0,2),[location,count],name+' '+key+' '+i);
        assert.equal(actual[2],content,name+' '+key+' '+i);
        if(offsets)assert.equal(await composer.evaluate(t=>t.scrollTop),Math.round(offsets[i]),name+' '+key+' '+i);
      }
    }
    await page.evaluate(()=>resizeComposer(81));
    const columns=require('../../tests/performance-baselines/macos-ai-composer-anchor-20261214/columns.json');
    const digits='0123456789';
    const mixed=Array.from({length:12},(_,i)=>i===3||i===9?'ab':digits).join('\n');
    const uniform=Array(12).fill(digits).join('\n');
    for(const [name,{start,steps}] of Object.entries(columns)){
      const text=name==='soft'?digits.repeat(64):['down','up'].includes(name)?uniform:mixed;
      await composer.fill(text);
      await composer.press('Control+Home');
      for(let i=0;i<start;i++)await composer.press('ArrowRight');
      await composer.evaluate((t,y)=>{t.scrollTop=y;},name==='up'?60:0);
      for(const [key,anchor,active,top] of steps){
        await composer.press(key);
        const actual=await composer.evaluate(t=>t.selectionDirection==='backward'?
          [t.selectionEnd,t.selectionStart]:[t.selectionStart,t.selectionEnd]);
        assert.deepEqual(actual,[anchor,active],name+' '+key);
        if(top!==undefined){
          const y=await composer.evaluate(async t=>{
            await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)));
            return t.scrollTop;
          });
          assert.equal(y,Math.round(top),name+' '+key+' viewport');
        }
      }
      assert.equal(await composer.inputValue(),text);
    }
    await composer.fill('左栏原稿');
    await page.setViewportSize({width:1000,height:800});
    await append('ab');
    await page.evaluate(() => renderConversation());
    await page.keyboard.press(undo);
    assert.match(await composer.inputValue(), /^左栏原稿a?$/);
    await page.keyboard.press(redo);
    assert.equal(await composer.inputValue(), '左栏原稿ab');
    await page.evaluate(() => openConversation('right'));
    await composer.focus();
    await page.keyboard.press(undo);
    assert.equal(await composer.inputValue(), '左栏原稿ab');
    assert.deepEqual(await page.evaluate(() => JSON.parse(localStorage.getItem(KEY)).conversations.map(row => row.draft)),
      ['左栏原稿ab', '左栏原稿ab']);

    await page.evaluate(() => {
      state.conversations.forEach(row => { row.draft = ''; });
      openConversation('left');
    });
    await append('ab');
    await erase();
    await page.evaluate(() => openConversation('right'));
    assert.equal(await composer.evaluate(editor => editor === document.activeElement), true);
    await page.keyboard.press(undo);
    assert.equal(await composer.inputValue(), '');
    await append('xy');
    assert.deepEqual(await page.evaluate(() => JSON.parse(localStorage.getItem(KEY)).conversations.map(row => row.draft)),
      ['', 'xy']);
    await page.locator('#send').click();
    assert.equal(await composer.inputValue(), '', await page.locator('#status').textContent());
    await composer.focus();
    await page.keyboard.press(undo);
    assert.equal(await composer.inputValue(), '');

    await page.goto(fixture('branching.html'));
    await page.evaluate(() => {
      const fixture = branchDemo.getState();
      fixture.sessions = [
        { id: 'root', title: '上游', draft: '左栏原稿ab', parent: null, source: null, turns: [
          { id: 'root-turn', question: '问题', answer: [{ id: 'source', kind: 'paragraph', text: '来源文字。' }] }
        ] },
        { id: 'child', title: '追问', draft: '左栏原稿', parent: 'root', turns: [],
          source: { blockId: 'source', endBlockId: 'source', textOffset: 0, endTextOffset: 2, quote: '来源' } }
      ];
      fixture.active = fixture.selected = 'child';
      fixture.pending = null;
      fixture.bookmarks = [];
      branchDemo.setState(fixture);
    });
    await append('ab');
    await page.locator('#back-source').click();
    await composer.focus();
    await page.keyboard.press(undo);
    assert.equal(await composer.inputValue(), '左栏原稿ab');
    assert.deepEqual(await page.evaluate(() => branchDemo.getState().sessions.map(row => row.draft)),
      ['左栏原稿ab', '左栏原稿ab']);
    await page.evaluate(() => {
      const fixture = branchDemo.getState();
      fixture.sessions.forEach(row => { row.draft = ''; });
      fixture.active = fixture.selected = 'child';
      branchDemo.setState(fixture);
    });
    await append('ab');
    await erase();
    await page.locator('#back-source').click();
    await composer.focus();
    await page.keyboard.press(undo);
    assert.equal(await composer.inputValue(), '');
    await append('xy');
    assert.deepEqual(await page.evaluate(() => branchDemo.getState().sessions.map(row => row.draft)), ['xy', '']);
    await composer.evaluate(editor => {
      const data = new DataTransfer();
      data.items.add(new File(['附件正文'], 'fixture.txt', { type: 'text/plain' }));
      editor.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
    });
    await page.waitForFunction(() => branchDemo.getState().sessions[0].attachments?.some(file => file.name === 'fixture.txt'));
    assert.equal(await composer.inputValue(), 'xy');
    await page.locator('#send').click();
    assert.equal(await composer.inputValue(), '', await page.locator('#status').textContent());
    await composer.focus();
    await page.keyboard.press(undo);
    assert.equal(await composer.inputValue(), '');

    assert.deepEqual(errors, []);
    console.log('PASS composer undo after refresh and draft changes with equal text or no text');
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
