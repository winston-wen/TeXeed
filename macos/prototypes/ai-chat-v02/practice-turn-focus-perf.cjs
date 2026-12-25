const assert = require('node:assert/strict');
const { writeFileSync } = require('node:fs');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');
const [before, after, output] = process.argv.slice(2);
(async () => {
    const browser = await chromium.launch({headless:true});
    async function scenario(file){
        const page = await browser.newPage({viewport:{width:780,height:750}});
        try {
            const cdp = await page.context().newCDPSession(page);
            await cdp.send('Performance.enable');
            await page.goto(pathToFileURL(path.resolve(file)).href);
            await page.evaluate(() => branchDemo.reset());
            await page.locator('#demo-forms').click();
            await page.locator('#demo-forms').click();
            await page.locator('#transcript .turn:has(.exercise)').first().locator('.time').last().evaluate(
                node => { node.tabIndex=-1; node.focus(); });
            await cdp.send('HeapProfiler.collectGarbage');
            await cdp.send('HeapProfiler.startSampling',{samplingInterval:4096,
                includeObjectsCollectedByMajorGC:true, includeObjectsCollectedByMinorGC:true});
            const duration = async () => 1000 * (await cdp.send('Performance.getMetrics')).metrics.find(m=>m.name==='TaskDuration').value;
            const sequence=[];
            const cpuStart=await duration();
            const start=performance.now();
            for(let i=0;i<5;i++){
                await page.keyboard.press('Tab');
                sequence.push(await page.evaluate(() => {
                    const node=document.activeElement;
                    const classes=['turn-question','sent-time','reply-time'];
                    return classes.find(name=>node.classList.contains(name)) ||
                        (node.matches('[data-block-id]') ? 'answer' : node.id || node.tagName);
                }));
            }
            await page.evaluate(() => new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
            const settled=performance.now()-start;
            const cpu=await duration()-cpuStart;
            const {profile}=await cdp.send('HeapProfiler.stopSampling');
            const visible=await page.evaluate(() => {
                const viewport=document.querySelector('#reader').getBoundingClientRect();
                return [...document.querySelectorAll('#reader :is(input,textarea,button,[tabindex])')].filter(node=>{
                    const rect=node.getBoundingClientRect();return rect.width&&rect.bottom>viewport.top&&rect.top<viewport.bottom;
                }).length;
            });
            return {sequence,settledMs:settled,cpuMs:cpu,heap:profile.samples.reduce((sum,sample)=>sum+sample.size,0),visible};
        } finally { await page.close(); }
    }
    try {
        const fixtures={before,after},pairs=[];
        for(let i=0;i<8;i++){
            const pair={};
            for(const side of i%2?['after','before']:['before','after']) pair[side]=await scenario(fixtures[side]);
            assert.deepEqual(pair.after.sequence,['turn-question','sent-time','answer','reply-time','composer']);
            if(i) pairs.push(pair);
        }
        writeFileSync(output,JSON.stringify({chromium:browser.version(),warmupPairs:1,viewport:[780,750],paired:pairs},null,2)+'\n');
        console.log('PASS browser cross-turn focus and seven pairs');
    } finally { await browser.close(); }
})().catch(error=>{ console.error(error); process.exitCode=1;});
