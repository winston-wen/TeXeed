'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const folder = process.argv[2] || path.resolve(__dirname, '../../../prototypes/ai-chat-v02');
const from = name => fs.readFileSync(path.join(folder, name), 'utf8');
const template = from('index.html');
const settings = template.match(/<section class="settings" id="settings"[\s\S]*?<\/section>/)[0].replace(' hidden', '');
const dialog = template.match(/<dialog id="workspace-delete-dialog"[\s\S]*?<\/dialog>/)[0];
const callbacks = from('app.js').match(/function prototypeModels\(provider\)[\s\S]*?(?=const connections = setupConnectionSettings)/)[0];
const profiles = [
  { id:'a', name:'目录 A', type:'oauth', identity:'fixture@example.invalid', model:'example-model-b', effort:'低' },
  { id:'b', name:'目录 B', type:'magpie', model:'codex/gpt-6.1-sol', effort:'很高' }
];
const origin = 'http://127.0.0.1/';

(async () => {
  const browser = await chromium.launch({ headless:true, args:['--disable-background-networking'] });
  try {
    const page = await browser.newPage({ viewport:{width:890,height:680} });
    const assets = new Map([
      [origin, { contentType:'text/html', body:`<!doctype html><meta charset="utf-8">
        <style>${from('connection-settings.css')}</style>${settings}${dialog}<span id="composer-workspace"></span>
        <script src="/composer-models.js"></script><script src="/connection-settings.js"></script>
        <script>
          const $ = id => document.getElementById(id);
          const state = {}, defaultModel = () => state.defaultModel, defaultEffort = () => state.defaultEffort;
          const renderComposerModelChoices = () => {};
          let catalogProvider;
          ${callbacks}
          localStorage.setItem('settings-models-workspaces', ${JSON.stringify(JSON.stringify({connections:profiles,activeId:'a'}))});
          setupConnectionSettings('settings-models', $('composer-workspace'), syncPrototypeModelCatalog, {});
        </script>` }],
      [origin + 'composer-models.js', { contentType:'text/javascript', body:from('composer-models.js') }],
      [origin + 'connection-settings.js', { contentType:'text/javascript', body:from('connection-settings.js') }]
    ]);
    await page.route('**/*', route => {
      const asset = assets.get(route.request().url());
      return asset ? route.fulfill(asset) : route.abort();
    });
    await page.goto(origin);
    const click = async control => {
      const bounds = await control.boundingBox();
      assert.ok(bounds && bounds.width > 0 && bounds.height > 0);
      await page.mouse.click(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2);
    };
    const model = page.locator('#settings-model');
    const effort = page.locator('#settings-effort');
    const edit = name => click(page.getByRole('button', { name:'编辑 ' + name }));
    const activate = name => click(page.getByRole('switch', { name:'激活 ' + name }));
    const back = () => click(page.locator('#connection-edit-back'));
    await edit('目录 A');
    assert.equal(await model.inputValue(), 'example-model-b');
    assert.equal(await effort.inputValue(), '低');
    assert.deepEqual(await model.locator('option').evaluateAll(rows => rows.map(row => row.value)), ['gpt-6.1-sol', 'example-model-b']);
    await back();
    await activate('目录 B');
    await edit('目录 B');
    assert.equal(await model.inputValue(), 'codex/gpt-6.1-sol');
    assert.equal(await effort.inputValue(), '很高');
    assert.deepEqual(await model.locator('option').evaluateAll(rows => rows.map(row => row.value)), ['codex/gpt-6.1-sol']);
    await back();
    await activate('目录 A');
    await edit('目录 A');
    assert.equal(await model.inputValue(), 'example-model-b');
    assert.equal(await effort.inputValue(), '低');
    console.log('PASS the prototype settings section already loads each active model catalog and preserves A/B/A defaults');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
