const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const data=JSON.parse(fs.readFileSync(__dirname+'/transcripts.json','utf8'));
const prompts=JSON.parse(fs.readFileSync(__dirname+'/prompts.json','utf8'));
const index=fs.readFileSync(__dirname+'/index.html','utf8').replace(/\r\n/g,'\n'),start=index.indexOf('const DATA=')+'const DATA='.length,end=index.indexOf(';\n',start);
assert.ok(start>='const DATA='.length&&end>start,'Built prototype must contain its generated data');
assert.deepEqual(JSON.parse(index.slice(start,end)).prompts,prompts,'Built prototype must use current default instructions');
assert.match(prompts.answer,/克制使用加粗/);
assert.match(prompts.answer,/不要用 LaTeX 公式拼出流程图、关系图或普通表格/);
assert.match(prompts.answer,/顺序流程优先用有序列表.*前后对比和结构化数据优先用 Markdown 管道表格/);
assert.match(prompts.answer,/纯数字优先直接写作普通文本/);
assert.ok(prompts.answer.includes('主动在相应分句末引用本回答中给出该步骤的公式') &&
 prompts.answer.includes('如公式 \\eqref{eq:receiver-w} 所示') && prompts.answer.includes('无对应公式时省略引用'));
assert.ok(prompts.answer.includes('公式 \\eqref{eq:first}、\\eqref{eq:second} 说明了……') &&
 prompts.answer.includes('每条依据分别引用，只有一条就只写一条') && prompts.answer.includes('同一分句对同一公式只引一次'));
assert.ok(prompts.answer.includes('取 512 或 64') && prompts.answer.includes('$x=512$') && prompts.answer.includes('用户明确指定排版'));
assert.match(prompts.answer,/首个分节标题必须使用 Markdown 一级标题 #/);
assert.match(prompts.answer,/不得跳过上级/);
assert.match(prompts.answer,/不要添加包裹全文的统一一级标题/);
assert.match(prompts.answer,/无需分节的简短回答不必添加标题/);
data.visualPreview=JSON.parse(fs.readFileSync(__dirname+'/visual-preview.json','utf8'));
// Run the shipped startup code with its real dependencies in build order.
const inline=index.lastIndexOf('<script>',start),ready=index.indexOf('const requests=',end);
assert.ok(inline>=0 && ready>end && ready<index.indexOf('</script>',end));
const source=index.slice(inline+'<script>'.length,ready);
for(const file of ['conversation-storage.js','app.js']){
 const js=fs.readFileSync(__dirname+'/'+file,'utf8').replace(/\r\n/g,'\n');
 assert.ok(index.includes(js.replace('/*__TRANSCRIPTS__*/',()=>index.slice(start,end))),file+' differs from the built prototype');
}
const normalKey='texeed-ai-baseline-v02';
const saved={sampleHistoryVersion:1,active:'personal',conversations:[{id:'personal',title:'已有会话',draft:'保留这份草稿',turns:[{id:'old',answer:'## 已编号旧标题',request:{displayInstructions:'原有用户自定义提示词'}}],entries:[]}],events:[]};
const store=new Map([[normalKey,JSON.stringify(saved)]]);
function open(search){const context=vm.createContext({URLSearchParams,location:{search},localStorage:{getItem:key=>store.get(key)||null}});vm.runInContext(source,context);return {key:vm.runInContext('KEY',context),state:JSON.parse(vm.runInContext('JSON.stringify(state)',context))};}
assert.deepEqual(open('').state,saved);
const preview=open('?preview=visual');
assert.equal(preview.key,normalKey+'-visual');
assert.equal(preview.state.active,'visual-flight');
assert.equal(preview.state.conversations[0].reading.top,0);
assert.deepEqual(JSON.parse(store.get(normalKey)),saved);
preview.state.conversations[0].draft='预览中的新草稿';
store.set(preview.key,JSON.stringify(preview.state));
assert.equal(open('?preview=visual').state.conversations[0].draft,'预览中的新草稿');
assert.equal(open('?preview=visual&test=1').key,normalKey+'-visual-test');
assert.deepEqual(open('').state,saved);
assert.equal(data.visualPreview.conversations[0].draft,'接下来，比较两种折法的稳定性。');
const oldPreview={...saved,conversations:[{...saved.conversations[0],turns:[{id:'kept',sections:{'kept-p0':true}}],reading:{anchor:'kept-p0'}}]};
store.set(preview.key,JSON.stringify(oldPreview));
const upgraded=open('?preview=visual').state;
assert.equal(upgraded.visualMediaVersion,1);assert.equal(upgraded.active,oldPreview.active);assert.deepEqual(upgraded.conversations[0],oldPreview.conversations[0]);
assert.equal(upgraded.conversations.filter(c=>c.id==='visual-media').length,1);
upgraded.conversations=upgraded.conversations.filter(c=>c.id!=='visual-media');store.set(preview.key,JSON.stringify(upgraded));
assert.equal(open('?preview=visual').state.conversations.some(c=>c.id==='visual-media'),false);
const customMedia={id:'visual-media',title:'已有图表会话',draft:'保留修改',turns:[],entries:[]};
store.set(preview.key,JSON.stringify({...oldPreview,conversations:[...oldPreview.conversations,customMedia]}));
assert.deepEqual(open('?preview=visual').state.conversations.find(c=>c.id==='visual-media'),customMedia);
const damaged=vm.createContext({URLSearchParams,location:{search:''},localStorage:{getItem:()=>'{bad json'}});
vm.runInContext(source,damaged);
assert.equal(vm.runInContext('conversationStorage.unreadable',damaged),true);
assert.equal(vm.runInContext('conversationStorage.save(state)',damaged),false);
console.log('PASS: isolated preview storage, retained drafts/folds and one-time media samples preserve existing and removed conversations.');
