'use strict';
const assert = require('node:assert/strict');
const {writeFileSync} = require('node:fs');
const {join, resolve} = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

async function sample(browser, entry, candidate) {
    const page = await browser.newPage({viewport: {width: 1000, height: 800}});
    try {
        await page.goto(pathToFileURL(resolve(entry)).href + '?test=1');
        await page.evaluate(async () => {
            await document.fonts.ready;
            const fixture = current();
            fixture.turns = [{id: 'preview-fixture', question: '图', answer: '图前。\n\n![原图](assets/flight-comparison.svg)\n\n图后。', segments: []}];
            fixture.draft = '原有草稿';
            renderConversation();
        });
        const origin = page.locator('#preview-fixture .zoomable-image');
        await origin.evaluate(image => image.decode());
        await origin.focus();
        await page.keyboard.press('Enter');
        await page.locator('#image-viewer').waitFor();
        await page.locator('#image-actual').click();
        for (let i = 0; i < 6; i++) await page.keyboard.press('+');
        await page.evaluate(() => {const view = document.getElementById('image-viewport'); view.scrollLeft=40; view.scrollTop=50;});
        const cdp = await page.context().newCDPSession(page);
        await cdp.send('HeapProfiler.collectGarbage');
        await cdp.send('HeapProfiler.startSampling', {samplingInterval: 4096, includeObjectsCollectedByMajorGC: true, includeObjectsCollectedByMinorGC: true});
        const timing = await page.evaluate(async () => {
            const minimize = document.getElementById('image-caption-minimize'), view = document.getElementById('image-viewport');
            const before = [view.scrollLeft, view.scrollTop];
            const start = performance.now();
            minimize.click();
            await new Promise(requestAnimationFrame);
            const restoreStart = performance.now();
            minimize.click();
            const dispatchMs = performance.now() - restoreStart;
            await new Promise(requestAnimationFrame);
            await new Promise(requestAnimationFrame);
            return {dispatchMs, settledMs: performance.now() - start, focus: document.activeElement.id,
                before, after: [view.scrollLeft,view.scrollTop],
                visibleControls: [...document.querySelectorAll('#image-viewer button')].filter(button => button.getBoundingClientRect().width).length};
        });
        const {profile} = await cdp.send('HeapProfiler.stopSampling');
        assert.deepEqual(timing.before, [40,50]);
        assert.equal(timing.focus, candidate ? 'image-actual' : 'image-close');
        if (candidate) assert.deepEqual(timing.after,timing.before);
        await page.keyboard.press('Escape');
        assert.equal(await page.locator('#composer').inputValue(), '原有草稿');
        return {...timing, sampledBytes: profile.samples.reduce((sum, sample) => sum + sample.size, 0)};
    } finally { await page.close(); }
}
(async () => {
    const [baseline, output, commit = 'cc0bdf31'] = process.argv.slice(2);
    const candidate = join(__dirname, 'index.html');
    const browser = await chromium.launch({headless: true});
    try {
        const pairs = [];
        for (let i=0; i<8; i++) {
            const pair={};
            for (const key of i%2 ? ['before','candidate'] : ['candidate','before']) {
                pair[key] = await sample(browser,key==='before'?baseline:candidate,key==='candidate');
            }
            if (i) pairs.push(pair);
        }
        const keys=['dispatchMs','settledMs','sampledBytes','visibleControls'];
        const differences=Object.fromEntries(keys.map(key=>[key,pairs.map(p=>p.candidate[key]-p.before[key]).sort((a,b)=>a-b)[3]]));
        writeFileSync(output, JSON.stringify({before:commit,version:browser.version(),medianPairedDifference:differences,pairs}, null, 2) + '\n');
        console.log(differences);
    } finally { await browser.close(); }
})().catch(error => {console.error(error); process.exitCode=1;});
