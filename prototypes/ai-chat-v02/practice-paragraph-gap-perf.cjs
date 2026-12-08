const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const [before, after, output] = process.argv.slice(2);
const waitForLayout = page => page.evaluate(() => new Promise(resolve => {
    requestAnimationFrame(() => requestAnimationFrame(resolve));
}));

(async () => {
    const browser = await chromium.launch({ headless: true });
    try {
        const pages = {};
        for (const [name, file] of Object.entries({ before, after })) {
            const page = await browser.newPage({ viewport: { width: 780, height: 750 } });
            const cdp = await page.context().newCDPSession(page);
            pages[name] = { page, cdp };
            await page.goto(pathToFileURL(file).href);
            await page.evaluate(() => branchDemo.reset());
            await page.locator('#demo-forms').click();
            await waitForLayout(page);
            await cdp.send('Performance.enable');
        }
        async function sample({ page, cdp }) {
            const field = page.locator('.exercise textarea');
            await field.fill('');
            await waitForLayout(page);
            await cdp.send('HeapProfiler.collectGarbage');
            await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
                includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
            const taskMillis = async () => 1000 * (await cdp.send('Performance.getMetrics')).metrics.find(
                row => row.name === 'TaskDuration').value;
            const cpuStart = await taskMillis();
            const start = performance.now();
            let geometry;
            for (const count of [2, 5, 9, 2]) {
                await field.fill(Array.from({ length: count }, (_, i) => '第 ' + (i + 1) + ' 行练习').join('\n'));
                await waitForLayout(page);
                geometry = await page.locator('.exercise-multiline').evaluate(box => {
                    const next = box.closest('label').nextElementSibling;
                    return { gap: next.getBoundingClientRect().top - box.getBoundingClientRect().bottom,
                        controls: [...box.closest('.exercise').querySelectorAll('input,button,textarea')].filter(
                            node => node.getClientRects().length).length, height: box.getBoundingClientRect().height };
                });
            }
            const settledMs = performance.now() - start;
            const cpuMs = await taskMillis() - cpuStart;
            const { profile } = await cdp.send('HeapProfiler.stopSampling');
            return { settledMs, cpuMs, ...geometry,
                sampledBytes: profile.samples.reduce((sum, row) => sum + row.size, 0) };
        }
        const pairs = [];
        for (let i = 0; i < 8; i++) {
            const pair = {};
            for (const side of i % 2 ? ['after', 'before'] : ['before', 'after']) pair[side] = await sample(pages[side]);
            assert.equal(pair.after.gap, 10);
            if (i) pairs.push(pair);
        }
        writeFileSync(output, JSON.stringify({ chromium: browser.version(), viewport: [780, 750],
            warmupPairs: 1, pairs }, null, 2) + '\n');
        console.log('PASS browser paragraph gap and seven pairs');
    } finally {
        await browser.close();
    }
})().catch(error => { console.error(error); process.exitCode = 1; });
