'use strict';
const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const [before, after, output] = process.argv.slice(2);
const viewport = { width: 1000, height: 800 };

(async () => {
    const browser = await chromium.launch({ headless: true });
    async function scenario(file) {
        const page = await browser.newPage({ viewport });
        try {
            const cdp = await page.context().newCDPSession(page);
            await cdp.send('Performance.enable');
            await page.goto(pathToFileURL(resolve(file)).href);
            await page.evaluate(() => branchDemo.reset());
            await page.locator('#demo-forms').click();
            await page.locator('#composer').fill('保留前次答案');
            await page.locator('#send').click();
            const field = page.locator('.exercise textarea');
            assert.equal(await field.isEditable(), false);
            await field.scrollIntoViewIfNeeded();
            await page.evaluate(() => document.fonts.ready.then(() => new Promise(resolve =>
                requestAnimationFrame(() => requestAnimationFrame(resolve)))));
            await cdp.send('HeapProfiler.collectGarbage');
            await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
                includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
            async function cpu() {
                const { metrics } = await cdp.send('Performance.getMetrics');
                return metrics.find(metric => metric.name === 'TaskDuration').value * 1000;
            }
            const baselineCPU = await cpu();
            const started = performance.now();
            await field.focus();
            await page.keyboard.press('Tab');
            await page.keyboard.down('Space');
            await page.keyboard.press('Escape');
            await page.keyboard.up('Space');
            await page.keyboard.press('Tab');
            await page.keyboard.press('Enter');
            await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
            const settledMilliseconds = performance.now() - started;
            const cpuMilliseconds = await cpu() - baselineCPU;
            const { profile } = await cdp.send('HeapProfiler.stopSampling');
            assert.equal(await field.isEditable(), true);
            const visibleControls = await page.evaluate(() => {
                const viewport = document.querySelector('#reader').getBoundingClientRect();
                return [...document.querySelectorAll('#reader :is(input,textarea,button)')].filter(node => {
                    const box = node.getBoundingClientRect();
                    return box.width && box.height && box.bottom > viewport.top && box.top < viewport.bottom;
                }).length;
            });
            return { settledMilliseconds, cpuMilliseconds, visibleControls,
                sampledBytes: profile.samples.reduce((sum, row) => sum + row.size, 0) };
        } finally { await page.close(); }
    }
    try {
        const fixtures = { before, after }, pairs = [];
        for (let i = 0; i < 8; i++) {
            const pair = {};
            for (const side of i % 2 ? ['after', 'before'] : ['before', 'after']) pair[side] = await scenario(fixtures[side]);
            if (i) pairs.push(pair);
        }
        writeFileSync(output, JSON.stringify({ chromium: browser.version(), viewport, warmupPairs: 1, pairs }, null, 2) + '\n');
    } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
