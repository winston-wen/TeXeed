'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const [baseline, candidate, output] = process.argv.slice(2);
const storageKey = 'texeed-oauth-activation-workspaces';
const unavailable = '该连接尚未配置完成或已被删除。';
const url = 'http://127.0.0.1/';

async function open(browser, directory, signedIn) {
  const from = name => fs.readFileSync(path.join(directory, name), 'utf8');
  const template = from('index.html');
  const settings = template.match(/<section class="settings" id="settings"[\s\S]*?<\/section>/)[0].replace(' hidden', '');
  const dialog = template.match(/<dialog id="workspace-delete-dialog"[\s\S]*?<\/dialog>/)[0];
  const playback = template.match(/<select id="playback-mode"[\s\S]*?<\/select>/)[0];
  const connections = [
    { id:'oauth', type:'oauth', name:'Fixture OAuth', identity:signedIn ? 'fixture@example.invalid' : '', model:'oauth-default', effort:'high' },
    { id:'other', type:'magpie', name:'Fixture Magpie', identity:'', model:'other-default', effort:'low' }
  ];
  const page = await browser.newPage({ viewport:{ width:890, height:680 } });
  await page.route('**/*', route => {
    const href = route.request().url();
    if (href === url) return route.fulfill({ contentType:'text/html', body:`<!doctype html><meta charset="utf-8">
      <style>${from('connection-settings.css')}</style>${settings}${dialog}
      <span id="composer-workspace"></span><label hidden>${playback}</label>
      <script src="/settings.js"></script><script>
        localStorage.setItem(${JSON.stringify(storageKey)}, ${JSON.stringify(JSON.stringify({connections, activeId:'other'}))});
        setupConnectionSettings('texeed-oauth-activation', document.querySelector('#composer-workspace'), () => {}, {});
      </script>` });
    if (href === `${url}settings.js`) return route.fulfill({ contentType:'text/javascript', body:from('connection-settings.js') });
    return route.abort();
  });
  await page.goto(url);
  await page.locator('[data-id="oauth"][role="switch"]').waitFor();
  return page;
}

async function verify(browser, directory) {
  const page = await open(browser, directory, true);
  try {
    const click = async control => {
      const bounds = await control.boundingBox();
      assert.ok(bounds && bounds.width > 0 && bounds.height > 0);
      await page.mouse.click(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2);
    };
    await click(page.getByRole('button', { name:'编辑 Fixture OAuth' }));
    await click(page.locator('#oauth-logout'));
    await page.waitForFunction(() => document.querySelector('#settings-status').textContent === '已退出模拟登录。',
      null, { polling:10 });
    await click(page.locator('#connection-edit-back'));
    const oauth = page.getByRole('switch', { name:'激活 Fixture OAuth' });
    const other = page.getByRole('switch', { name:'激活 Fixture Magpie' });
    const saved = () => page.evaluate(key => localStorage.getItem(key), storageKey);
    const before = await saved();
    await click(oauth);
    assert.equal(await page.locator('#settings-status').textContent(), unavailable);
    assert.equal(await oauth.getAttribute('aria-checked'), 'false');
    assert.equal(await other.getAttribute('aria-checked'), 'true');
    assert.equal(await saved(), before);
  } finally { await page.close(); }
}

async function sample(browser, directory) {
  const page = await open(browser, directory, false);
  try {
    const session = await page.context().newCDPSession(page);
    await session.send('HeapProfiler.startSampling', { samplingInterval:128 });
    const result = await page.evaluate(async () => {
      const oauth = document.querySelector('[data-id="oauth"][role="switch"]');
      const start = performance.now();
      oauth.click();
      const dispatchMs = performance.now() - start;
      const visibleControls = [...document.querySelectorAll('#settings :is(button,input,select)')]
        .filter(control => control.getClientRects().length > 0).length;
      const layoutMs = performance.now() - start;
      await new Promise(resolve => setTimeout(resolve, 32));
      const settledMs = performance.now() - start;
      const active = document.querySelector('[role="switch"][aria-checked="true"]').dataset.id;
      return { dispatchMs, layoutMs, settledMs, visibleControls, active };
    });
    const { profile } = await session.send('HeapProfiler.stopSampling');
    assert.equal(result.active, 'other');
    return { ...result, sampledBytes:profile.samples.reduce((total, entry) => total + entry.size, 0) };
  } finally { await page.close(); }
}

(async () => {
  const browser = await chromium.launch({ headless:true, args:['--disable-background-networking'] });
  try {
    await verify(browser, candidate || baseline);
    if (output) {
      const samples = [];
      for (let index = 0; index < 8; index++) {
        const pair = index % 2 === 0 ? { baseline:await sample(browser, baseline), candidate:await sample(browser, candidate) }
          : { candidate:await sample(browser, candidate), baseline:await sample(browser, baseline) };
        if (index > 0) samples.push(pair);
      }
      fs.writeFileSync(output, JSON.stringify({ browser:browser.version(), samples }, null, 2) + '\n');
    }
    console.log('PASS production settings section toggles and simulated logout; active connection and stored profiles preserved');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
