'use strict';
const assert = require('node:assert/strict');
const {pathToFileURL} = require('node:url');
const {resolve} = require('node:path');
const {chromium} = require(process.env.TEXEED_PLAYWRIGHT_PATH || 'playwright');

async function main() {
    const browser = await chromium.launch({headless:true,args:['--in-process-gpu','--enable-precise-memory-info']});
    try {
        const page = await browser.newPage({viewport:{width:740,height:810}});
        const fixture = [
            '| 左栏 | 中列甲 | 中列乙 | 中列丙 | 中列丁 | 右栏 |',
            '| --- | --- | --- | --- | --- | --- |',
            '| 左侧甲👩🏽‍💻末尾 | 中间AAA_111111111111111111111111111 | 中间BBB_222222222222222222222222222 | 中间CCC_333333333333333333333333333 | 中间DDD_444444444444444444444444444 | 远右旧句ABCDE末尾 |',
            '| 左侧独立行 | 检查列一 | 检查列二 | 检查列三 | 检查列四 | 另一行右侧 |'
        ].join('\n');
        await page.goto(pathToFileURL(resolve(process.argv[2] || __dirname,'index.html')).href+'?test=1');
        const parent = await page.evaluate(table=>{
            const c=current();
            c.turns=[
                {id:'wide-source',question:'看数据',segments:[],answer:'# 表格原位\n\n'+table+'\n\n旁边公式 $x^2$ 不变。'},
                {id:'after-source',question:'不相关轮次',segments:[],answer:'独立段落保留。'}
            ];
            c.draft='上游未提交草稿';
            c.permission='完全访问';
            c.entries=[];
            state.reviewPinnedTurns=[];state.reviewTemporaryTurns=[];
            renderConversation();persist();
            return c.id;
        }, fixture);
        await page.waitForFunction(()=>!restoring);
        const row = page.locator('#wide-source table tbody tr').first();
        const leftCase = process.env.TEXEED_LEFT_TABLE_ORIGIN === '1';
        const before = leftCase ? '左侧甲👩🏽‍💻末尾' : '远右旧句ABCDE末尾';
        const after = leftCase ? '左侧乙👩🏽‍💻更新' : '远右新稿XYZDE末尾';
        const quote = leftCase ? '左侧甲👩🏽‍💻' : '远右旧句AB';
        const target = leftCase ? row.locator('td').first() : row.locator('td').last();
        const wrap = page.locator('#wide-source .table-wrap').first();
        const start = await wrap.evaluate(el=>({w:el.clientWidth,full:el.scrollWidth}));
        assert.ok(start.full > start.w + 150,JSON.stringify(start));

        await target.scrollIntoViewIfNeeded();
        const point=await target.evaluate((cell,quote)=>{
            const range=document.createRange(),text=cell.firstChild;
            range.setStart(text,0);range.setEnd(text,quote.length);
            const selected=getSelection();selected.removeAllRanges();selected.addRange(range);
            const r=range.getBoundingClientRect();
            return {x:r.left+10,y:r.top+r.height/2};
        },quote);
        await page.mouse.click(point.x,point.y,{button:'right'});
        await page.locator('#branch-conversation').click();
        const child=await page.evaluate(()=>current().id);
        assert.notEqual(child,parent);
        const origin=await page.evaluate(()=>structuredClone(current().branchSource));
        assert.equal(origin.quote,quote);
        await page.locator('#composer').fill('下游未提交草稿');
        await page.locator('#branch-origin-return').click();
        assert.equal(await page.locator('#composer').inputValue(),'上游未提交草稿');

        await row.locator('td').first().click({button:'right'});
        await page.locator('#revision-ai').click();
        const dialog=page.getByRole('dialog',{name:'AI 改稿 · 原型模拟'});
        assert.equal(await page.locator('#composer').inputValue(),'请改写第 1 轮：上游未提交草稿');
        await page.locator('#composer').fill('请改写第 1 轮：把「'+before+'」改为「'+after+'」');
        await page.locator('#send').click();
        await dialog.waitFor({state:'hidden'});
        assert.equal(await target.textContent(),after,await page.evaluate(()=>JSON.stringify({
            status:$('status').textContent,draft:current().draft,turns:current().turns.map(t=>[t.question,t.answer.slice(0,70)])
        })));
        assert.deepEqual(await page.evaluate(()=>current().turns[0].readingRevisions.map(r=>r.author)),['AI']);

        const legacy = process.env.TEXEED_LEGACY_TABLE_ORIGIN === '1';
        await page.evaluate(({child,legacy})=>{
            const conversation=state.conversations.find(c=>c.id===child);
            if(legacy)delete conversation.branchSource.tableEndpoint;
            openConversation(child);
            persist();
        },{child,legacy});
        await page.reload();
        await page.evaluate(()=>document.fonts.ready);
        assert.equal(await page.locator('#composer').inputValue(),'下游未提交草稿');
        const saved=await page.evaluate(()=>structuredClone(current().branchSource));
        assert.equal(saved.quote,origin.quote);
        assert.equal(saved.endTextOffset,origin.endTextOffset);
        const measure=process.env.TEXEED_TABLE_ORIGIN_MEASURE==='1';
        if(measure)await page.evaluate(()=>{
            const marker=document.getElementById('branch-origin-return');
            marker.addEventListener('click',()=>{
                const start=performance.now(),heap=performance.memory.usedJSHeapSize;
                window.addEventListener('click',()=>{
                    const synchronousMS=performance.now()-start;
                    requestAnimationFrame(()=>requestAnimationFrame(()=>{
                        const view=document.getElementById('reader').getBoundingClientRect();
                        const controls=[...document.querySelectorAll('#reader button,#reader input,#reader textarea,#reader select,#reader a')].filter(el=>{
                            const r=el.getBoundingClientRect(),clip=el.closest('.table-wrap')?.getBoundingClientRect();
                            return r.width&&r.height&&r.right>Math.max(view.left,clip?.left??view.left)&&
                                r.left<Math.min(view.right,clip?.right??view.right)&&r.bottom>view.top&&r.top<view.bottom;
                        }).length;
                        window.tableReturnSample={synchronousMS,settledMS:performance.now()-start,
                                                  netHeapBytes:performance.memory.usedJSHeapSize-heap,visibleControls:controls};
                    }));
                },{once:true});
            },{capture:true,once:true});
        });
        await page.locator('#branch-origin-return').click();
        const observe=()=>target.evaluate((cell,offset)=>{
            const scroller=cell.closest('.table-wrap'),reader=document.getElementById('reader');
            const content=scroller.getBoundingClientRect(),area=reader.getBoundingClientRect();
            const selection=getSelection(),text=cell.firstChild;
            const r=document.createRange();r.setStart(text,offset);r.collapse(true);
            const caret=r.getBoundingClientRect();
            return {localX:scroller.scrollLeft,readerX:reader.scrollLeft,viewport:[content.left,content.right],
                    endpoint:[caret.left,caret.top],owner:selection.anchorNode?.parentElement?.closest('td')===cell,
                    offset:selection.anchorOffset,visibleColumn:caret.left>=content.left-1&&caret.left<=content.right+1,
                    visibleRow:caret.top>=area.top&&caret.bottom<=area.bottom};
        },quote.length);
        const early=await observe();
        // The tab initially instantiates KaTeX and emoji faces. Check the
        // selected cell immediately and use settled glyph ink for the drift check.
        await page.evaluate(()=>document.fonts.ready);
        const returned=await observe();
        assert.equal(early.localX,returned.localX);
        assert.equal(early.endpoint[1],returned.endpoint[1]);
        assert.equal(early.owner,true);
        assert.equal(early.offset,returned.offset);
        if(measure){
            await page.waitForFunction(()=>!!window.tableReturnSample);
            console.log(JSON.stringify({legacy,leftCase,returned,sample:await page.evaluate(()=>window.tableReturnSample)}));
            return;
        }
        console.log(JSON.stringify({legacy,leftCase,returned}));
        assert.ok((leftCase?returned.localX===0:returned.localX>0) && returned.readerX===0 && returned.visibleColumn&&returned.visibleRow&&
                  returned.owner && returned.offset===quote.length,JSON.stringify(returned));
        assert.equal(await page.locator('#composer').inputValue(),'','发送改稿使用主草稿，并在可靠保存后清空');
        assert.equal(await page.locator('#after-source .answer').innerText(),'独立段落保留。');
        assert.equal(await page.locator('#wide-source [data-open-child]').count(),1);
        assert.equal(await page.locator('#wide-source .math[data-tex="x^2"]').count(),1);
        await page.waitForTimeout(220);
        assert.deepEqual(await observe(),returned);
    } finally { await browser.close(); }
}

main().catch(error=>{console.error(error);process.exitCode=1;});
