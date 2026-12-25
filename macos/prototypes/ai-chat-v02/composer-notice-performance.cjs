'use strict';

const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

const [baseline, output] = process.argv.slice(2);
const draft = '第一行\n第二行\n第三行\n第四行\n第五行\n第六行';
const phrase = '这里是用于核对折行的临时状态提示。';
const messages = ['这里是临时状态提示。', phrase.repeat(7), phrase.repeat(8), phrase.repeat(18),
    'AI connection timed out；请重试。', ''];

async function open(browser, file) {
    const page = await browser.newPage({ viewport: { width: 780, height: 750 } });
    const cdp = await page.context().newCDPSession(page);
    await page.goto(pathToFileURL(path.resolve(file)).href + '?test=1');
    await cdp.send('Performance.enable');
    await page.evaluate(async draft => {
        current().turns = [{
            id: 'notice-fixture', question: '检查视口',
            answer: Array.from({ length: 32 }, (_, i) =>
                '这是用于核对阅读位置的第 ' + (i + 1) + ' 段。').join('\n\n'),
            sentAt: '2026-12-08T10:00:00Z', answeredAt: '2026-12-08T10:01:00Z'
        }];
        current().draft = draft;
        renderConversation();
        await document.fonts.ready;
        await new Promise(requestAnimationFrame);
        $('reader').scrollTop = 400;
    }, draft);
    return { page, cdp };
}

async function measure({ page, cdp }) {
    await cdp.send('HeapProfiler.collectGarbage');
    await cdp.send('HeapProfiler.startSampling', { samplingInterval: 4096,
        includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true });
    const cpu = async () => 1000 * (await cdp.send('Performance.getMetrics')).metrics.find(row =>
        row.name === 'TaskDuration').value;
    const beginning = await cpu();
    const readout = await page.evaluate(async messages => {
        const reader = $('reader');
        const notice = $('status');
        const box = element => {
            const { x, y, width, height } = element.getBoundingClientRect();
            return [x, y - document.querySelector('.chat').getBoundingClientRect().y, width, height];
        };
        const phases = [];
        const position = reader.scrollTop;
        let dispatchMs = 0;
        const start = performance.now();
        for (const message of messages) {
            const before = performance.now();
            status(message);
            const viewport = box(reader);
            const label = box(notice);
            dispatchMs += performance.now() - before;
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
            phases.push({ viewport, label, scroll: reader.scrollTop, title: notice.title,
                overflow: getComputedStyle(notice).overflow, ink: getComputedStyle(notice).color });
        }
        const visibleControls = [...document.querySelectorAll('.chat :is(button,textarea,select)')]
            .filter(control => control.getClientRects().length > 0).length;
        return { dispatchMs, settledMs: performance.now() - start, phases, position,
            visibleControls, draft: $('composer').value };
    }, messages);
    const cpuMs = await cpu() - beginning;
    const { profile } = await cdp.send('HeapProfiler.stopSampling');
    return { ...readout, cpuMs, sampledBytes: profile.samples.reduce((sum, sample) => sum + sample.size, 0) };
}

(async () => {
    const browser = await chromium.launch({ headless: true, executablePath: process.env.TEXEED_BROWSER_PATH });
    try {
        const pages = {
            before: await open(browser, baseline),
            candidate: await open(browser, path.join(__dirname, 'index.html'))
        };
        const pairs = [];
        for (let i = 0; i < 8; i++) {
            const pair = {};
            for (const side of i % 2 ? ['candidate', 'before'] : ['before', 'candidate'])
                pair[side] = await measure(pages[side]);
            const result = pair.candidate;
            assert.equal(result.draft, draft);
            assert.ok(result.position > 0);
            assert.ok(result.phases.every(phase => phase.scroll === result.position));
            for (const [i, expected] of [14.63, 29.26, 43.89, 44, 14.63, 0].entries()) {
                const phase = result.phases[i];
                assert.ok(Math.abs(phase.label[3] - expected) < 0.1, JSON.stringify(phase));
                assert.equal(phase.title, messages[i]);
                assert.equal(phase.overflow, 'hidden');
                if (expected) assert.deepEqual([phase.label[0], phase.label[2]], [26, 732]);
            }
            if (i) pairs.push(pair);
        }
        const page = pages.candidate.page;
        await page.evaluate(message => {
            document.documentElement.dataset.theme = 'light';
            status(message);
        }, messages[4]);
        assert.equal(await page.locator('#status').evaluate(node => getComputedStyle(node).color), 'rgb(101, 109, 118)');
        writeFileSync(output, JSON.stringify({ chromium: browser.version(), panelSize: [780, 700],
            warmupPairs: 1, settleAnimationFrames: 2, pairs }, null, 2) + '\n');
        console.log('PASS browser status geometry, clipping, palette, tooltip, draft and scroll position');
    } finally {
        await browser.close();
    }
})().catch(error => { console.error(error); process.exitCode = 1; });
