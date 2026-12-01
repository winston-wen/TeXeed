'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
let chromium;
try { ({ chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright')); }
catch { console.log('SKIP settings login: Playwright unavailable'); process.exit(0); }

(async () => {
  const browser = await chromium.launch({ headless: true, ...(process.env.TEXEED_BROWSER_PATH ? { executablePath: process.env.TEXEED_BROWSER_PATH } : {}) });
  try {
    const page = await browser.newPage({ viewport: { width: 849, height: 932 } });
    const errors = []; page.on('pageerror', error => errors.push(error.message));
    await page.goto(pathToFileURL(path.join(__dirname, 'index.html')).href + '?test=1');
    await page.locator('#composer').fill('保留未发送的草稿');
    await page.locator('#ai-menu-button').click(); await page.locator('#ai-settings').click();
    const account = page.getByRole('combobox', { name: 'ChatGPT 账号与工作区' });
    const connection = page.locator('#settings-connection');
    const workspace = page.locator('#composer-workspace');
    assert.deepEqual(await account.locator('option').allTextContents(), [
      '个人账户 · member@example.com',
      '示例团队 · member@example.com',
      '未命名工作区 · member@example.com',
    ]);
    assert.equal(await connection.innerText(), 'ChatGPT · 个人账户 · member@example.com');
    await page.locator('[data-setting="add"]').click();
    assert.equal(await page.locator('#settings-account').isEnabled(), true, '登录期间账号选择可用');
    assert.equal(await page.locator('#settings-use-key').isEnabled(), true, '登录期间连接方式可用');
    assert.equal(await page.locator('#settings-effort').isEnabled(), true, '登录期间推理强度可用');
    assert.equal(await page.locator('[data-setting="login"]').isEnabled(), true, '登录期间可重试');
    assert.equal(await page.locator('#settings-cancel').isEnabled(), true);
    assert.match(await page.locator('#settings-status').innerText(), /模拟浏览器授权/);
    if (process.env.TEXEED_SCREENSHOT_PATH) await page.screenshot({ path: process.env.TEXEED_SCREENSHOT_PATH });
    await account.selectOption({ label: '示例团队 · member@example.com' });
    await page.waitForFunction(() => document.getElementById('settings-status').textContent.includes('模拟操作已完成'));
    assert.equal(await account.inputValue(), 'team', '后一次切换生效');
    assert.equal(await connection.innerText(), 'ChatGPT · 示例团队 · member@example.com');
    assert.equal(await workspace.textContent(), '示例团队', '对话底栏同步设置中的工作区');
    await page.waitForTimeout(1700);
    assert.match(await page.locator('#settings-status').innerText(), /模拟操作已完成/, '被替代的旧登录不会覆盖新状态');
    await page.locator('[data-setting="login"]').click();
    await page.waitForFunction(() => document.getElementById('settings-status').textContent.includes('模拟登录失败'));
    assert.equal(await page.locator('#settings-cancel').isDisabled(), true);
    assert.equal(await page.locator('#settings-account').isEnabled(), true, '失败后无需重开即可切换');
    await page.locator('[data-setting="login"]').click(); await page.locator('#settings-cancel').click();
    await page.waitForTimeout(1700);
    assert.match(await page.locator('#settings-status').innerText(), /已取消/, '取消后不会由过期回调变回失败');
    await account.selectOption('unknown');
    assert.equal(await connection.innerText(), 'ChatGPT · 未命名工作区 · member@example.com');
    await page.locator('#settings-name-workspace').click();
    await page.locator('#workspace-name').fill('另一个团队');
    await page.getByRole('button', { name: '保存', exact: true }).click();
    assert.equal(await connection.innerText(), 'ChatGPT · 另一个团队 · member@example.com');
    assert.equal(await workspace.textContent(), '另一个团队');
    await page.locator('[data-setting="add"]').click(); await page.locator('#settings-use-key').check();
    assert.match(await page.locator('#settings-status').innerText(), /已切换示例连接方式/);
    assert.equal(await connection.innerText(), 'API Key · 单独计费');
    assert.equal(await workspace.textContent(), 'API Key');
    await page.locator('#settings-use-key').uncheck();
    assert.equal(await workspace.textContent(), '另一个团队');
    await page.setViewportSize({ width: 390, height: 800 });
    const narrow = await page.evaluate(() => ({ width: document.documentElement.scrollWidth, viewport: innerWidth }));
    assert.ok(narrow.width <= narrow.viewport, '窄屏设置不应撑宽整个页面');
    if (process.env.TEXEED_NARROW_SCREENSHOT_PATH) await page.screenshot({ path: process.env.TEXEED_NARROW_SCREENSHOT_PATH });
    await page.locator('[data-tab]').first().click();
    assert.equal(await page.locator('#composer').inputValue(), '保留未发送的草稿', '切换设置和账号不清空对话草稿');
    assert.equal(await workspace.evaluate(label => label.previousElementSibling.className + ' ' + label.nextElementSibling.id), 'usage model');
    assert.equal(await workspace.isVisible(), true);
    if (process.env.TEXEED_COMPOSER_SCREENSHOT_PATH) {
      await page.setViewportSize({ width: 849, height: 932 });
      await page.locator('.composer-toolbar').screenshot({ path: process.env.TEXEED_COMPOSER_SCREENSHOT_PATH });
    }
    await page.reload();
    assert.equal(await workspace.textContent(), '另一个团队', '重开保留本地工作区名称与选择');
    assert.equal(await page.locator('#composer').inputValue(), '保留未发送的草稿');
    await page.setViewportSize({ width: 849, height: 932 });
    await page.locator('#ai-menu-button').click(); await page.locator('#ai-settings').click();
    await page.locator('[data-setting="logout"]').click();
    await page.waitForFunction(() => document.getElementById('composer-workspace').textContent === '未登录');
    assert.equal(await connection.innerText(), 'ChatGPT · 未登录');

    const remove = page.locator('#settings-delete-workspace');
    const confirmRemove = page.getByRole('dialog', { name: '删除连接' });
    const remainingAccounts = () => account.locator('option:not(:disabled)').allTextContents();
    await account.selectOption('team');
    await remove.click();
    assert.match(await confirmRemove.innerText(), /从 TeXeed 删除「示例团队 · member@example.com」/);
    assert.equal(await page.locator('#workspace-delete-cancel').evaluate(button => button === document.activeElement), true);
    await confirmRemove.getByRole('button', { name: '取消' }).click();
    assert.equal(await account.inputValue(), 'team');
    assert.equal((await remainingAccounts()).length, 3);
    await page.setViewportSize({ width: 390, height: 800 });
    await remove.click();
    assert.ok(await confirmRemove.evaluate(dialog => dialog.getBoundingClientRect().right <= innerWidth), '窄屏仍可完整显示删除对话框');
    if (process.env.TEXEED_DELETE_SCREENSHOT_PATH) await page.screenshot({ path: process.env.TEXEED_DELETE_SCREENSHOT_PATH });
    await confirmRemove.getByRole('button', { name: '删除', exact: true }).click();
    assert.equal(await account.inputValue(), '', '删除当前项不自动切换到其他账号');
    assert.equal(await remove.isDisabled(), true);
    assert.deepEqual(await remainingAccounts(), ['个人账户 · member@example.com', '另一个团队 · member@example.com']);
    assert.equal(await workspace.textContent(), '未登录');
    await page.reload();
    assert.equal(await workspace.textContent(), '未登录');
    assert.equal(await page.locator('#composer').inputValue(), '保留未发送的草稿');
    await page.locator('#ai-menu-button').click(); await page.locator('#ai-settings').click();
    assert.deepEqual(await remainingAccounts(), ['个人账户 · member@example.com', '另一个团队 · member@example.com']);
    await account.selectOption('unknown');
    await page.locator('#settings-use-key').check();
    await remove.click();
    await confirmRemove.getByRole('button', { name: '删除', exact: true }).click();
    assert.equal(await page.locator('#settings-use-key').isChecked(), true);
    assert.equal(await workspace.textContent(), 'API Key', '删除 ChatGPT 连接不切换 API Key 模式');
    await page.reload();
    assert.equal(await workspace.textContent(), 'API Key');
    await page.locator('#ai-menu-button').click(); await page.locator('#ai-settings').click();
    assert.deepEqual(await remainingAccounts(), ['个人账户 · member@example.com']);
    await page.locator('#settings-use-key').uncheck();
    await account.selectOption('personal');
    await remove.click();
    await confirmRemove.getByRole('button', { name: '删除', exact: true }).click();
    assert.deepEqual(await remainingAccounts(), []);
    assert.equal(await account.inputValue(), '');
    assert.equal(await workspace.textContent(), '未登录');
    assert.deepEqual(errors, []);
    console.log('PASS settings: login recovery, workspace labels, confirmed local deletion, remaining connections, API Key mode and retained draft.');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
