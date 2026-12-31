
'use strict';
const DATA=/*__TRANSCRIPTS__*/;
const $=id=>document.getElementById(id);
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const VISUAL_PREVIEW=new URLSearchParams(location.search).get('preview')==='visual';
const REVIEW_PREVIEW=new URLSearchParams(location.search).get('preview')==='review';
const PDF_PIN_PREVIEW=new URLSearchParams(location.search).get('preview')==='pdf-pins';
const SOURCE_PIN_PREVIEW=new URLSearchParams(location.search).get('preview')==='source-pins';
const KEY='texeed-ai-baseline-v02'+(VISUAL_PREVIEW?'-visual':REVIEW_PREVIEW?'-review':PDF_PIN_PREVIEW?'-pdf-pins':SOURCE_PIN_PREVIEW?'-source-pins':'')+(location.search.includes('test=1')?'-test':'');
const clone=x=>JSON.parse(JSON.stringify(x));
const BUNDLED_TURNS=[...DATA.turns,...DATA.sampleConversations.flatMap(c=>c.turns),...DATA.visualPreview.conversations.flatMap(c=>c.turns)];
const pdfPinDocuments=[{name:'a.pdf',revision:'theme-a',page:1,zoom:.7},{name:'b.pdf',revision:'theme-b',page:1,zoom:.7}];
function fresh(){
 const conversations=VISUAL_PREVIEW?clone(DATA.visualPreview.conversations):[{id:'collected',title:DATA.title,updatedAt:DATA.updatedAt,turns:clone(DATA.turns),entries:clone(DATA.entries),next:DATA.next,draft:DATA.draft,permission:'完全访问'},...clone(DATA.sampleConversations)];
 if(PDF_PIN_PREVIEW){
  const notes=['甲区原稿','乙区原稿'],regions=[[75,90,100,50],[220,165,80,42]];
  const image='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==';
  const entries=pdfPinDocuments.map((pdf,index)=>{
   const [x,y,width,height]=regions[index];
   return {id:'pdf-note-'+index,number:index+1,title:'PDF 第 1 页 · 区域',question:notes[index],selected:true,state:'待提交',
    sources:[],pdfRevision:pdf.revision,pdf:[{page:1,x,y,width,height,image}]};
  });
  conversations.unshift({id:'pdf-pins',title:'PDF 批注',turns:[],entries,next:3,draft:'保留主草稿',permission:'完全访问'});
 }
 if(SOURCE_PIN_PREVIEW){
  const text='First sentence.';
  const source={file:'main.tex',start:3,end:3,offset:sourcePinFixture['main.tex'].indexOf(text),text};
  const entry={id:'source-pin-note',number:1,title:'main.tex · 源码批注',question:'原批注甲',selected:true,state:'待提交',sources:[source]};
  conversations.unshift({id:'source-pins',title:'源码批注',turns:[],entries:[entry],next:2,draft:'保留主输入草稿',permission:'完全访问'});
 }
 return {sampleHistoryVersion:1,visualMediaVersion:1,active:conversations[0].id,conversations,events:[]};
}
const conversationStorage=createConversationStorage(KEY,localStorage,body=>JSON.stringify(body,function(key,value){return key==='processCollapsed'?undefined:key==='answerHtml'&&[...BUNDLED_TURNS,DATA.playback].some(t=>t.answer===this.answer)?undefined:value;}));
let state=conversationStorage.restore();
if(!state?.conversations?.length)state=fresh();
if(REVIEW_PREVIEW&&!state.reviewDemoVersion){const prefix='一次修改可以保留 ',old='AI 回答的原文',added='AI 原始回答',suffix='，同时让新的表述更准确。',answer=prefix+old+suffix+'\n\n这份历史修改稿只读；可以选择文字添加评论，并回复已有评论。';const turn={id:'review-demo-turn',question:'如何在 AI 回答中保留我的修改和评论？',answer,sentAt:'2026-11-06T10:00:00+08:00',answeredAt:'2026-11-06T10:00:12+08:00',segments:[],reviewDraft:{blocks:{'review-demo-turn-p0':{original:prefix+old+suffix,runs:[{kind:'ai',text:prefix},{kind:'deleted',text:old},{kind:'user',text:added},{kind:'ai',text:suffix}]}},comments:[{id:'review-demo-comment',turn:'review-demo-turn',block:'review-demo-turn-p0',start:prefix.length,end:prefix.length+added.length,quote:added,text:'这里的说法是否更准确？',replies:['可以，这样更容易看出原件会被保留。'],resolved:false}]}};const c={id:'review-demo',title:'回答与评论示例',turns:[turn],entries:[],next:1,draft:'',permission:'完全访问'};state={sampleHistoryVersion:1,visualMediaVersion:1,reviewDemoVersion:1,active:c.id,conversations:[c],events:[]};}
// Add sample history once to existing browser storage.
if(!state.sampleHistoryVersion){for(const c of DATA.sampleConversations)if(!state.conversations.some(existing=>existing.id===c.id))state.conversations.push(clone(c));state.sampleHistoryVersion=1;}
if(VISUAL_PREVIEW&&!state.visualMediaVersion){for(const c of DATA.visualPreview.conversations.filter(c=>c.id==='visual-media'))if(!state.conversations.some(existing=>existing.id===c.id))state.conversations.push(clone(c));state.visualMediaVersion=1;}
const requests=new Map(),composerHeights=new Map();
const {relationId}=TeXeedBranchNavigation;
const toolTab=id=>id==='settings'||id==='history'||relationId(id)!==null;
let activeView=state.active,openTabs=(state.openTabs||[state.active]).filter(id=>id==='settings'||id==='history'||
 state.conversations.some(c=>c.id===(relationId(id)??id)));
const branchNavigation=TeXeedBranchNavigation.mount({conversations:()=>state.conversations,current,
 open:openConversation,returnToSource:returnBranchOrigin,openGraph:showView});
let annotationOwner=null,answerMarkTarget=null,documentTargetID=state.documentTargetID??null;
let running=null,editing=null,context=null,searchQuery=null,matchIndex=0,matches=[];
let composerItems=null;
let composerChoices=null;
let composerOptions=null;
let composerItemsFocusOnly=null;
const searchAnswers=new WeakMap();
function current(){return state.conversations.find(c=>c.id===state.active)||state.conversations[0];}
function defaultModel(){return state.defaultModel||'gpt-6.1-sol';}
function defaultEffort(){return state.defaultEffort||'高';}
function conversationModel(c=current()){return c.model||defaultModel();}
function conversationEffort(c=current()){return c.effort ?? (conversationModel(c)===defaultModel()?defaultEffort():prototypeComposerModels.serverDefault);}
let catalogProvider='responses';
function renderComposerModelChoices(){
 const model=catalogProvider?conversationModel():current().model||'', models=prototypeModels(catalogProvider);
 prototypeComposerModels.setOptions($('model'),models,model);
 const effort=catalogProvider?conversationEffort():current().effort||prototypeComposerModels.serverDefault;
 prototypeComposerModels.setOptions($('effort'),prototypeComposerModels.effortOptions(catalogProvider?model:''),effort);
 prototypeComposerModels.renderUsage($('context-usage'),models.some(([id])=>id===model)?model:'',current().contextUsage);
}
function persist(changedConversation){
 try{
  if(conversationStorage.save(state,changedConversation))return true;
  status(conversationStorage.unreadable?'会话目录无法读取，已停止保存。请保留本地数据和草稿。':'其他页面已更新会话，本页修改未保存。请先复制本页草稿，再刷新页面。');
 }catch{status('会话保存失败，请检查浏览器存储空间。');}
 return false;
}
function record(action,detail={}){state.events.push({at:new Date().toISOString(),action,...detail});state.events=state.events.slice(-250);persist();}
let answerMarkingStatusTimer=null;
function status(text){
 if(answerMarkingStatusTimer!==null){clearTimeout(answerMarkingStatusTimer);answerMarkingStatusTimer=null;}
 const notice=$('status');
 notice.textContent=text;
 notice.title=text;
 notice.hidden=!text;
}
function time(value,short=false){if(!value)return '';const d=new Date(value);const parts=new Intl.DateTimeFormat('sv-SE',{timeZone:'Asia/Shanghai',year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',second:'2-digit',hour12:false}).format(d);return short?parts.slice(-8):parts.replace(' ',' (+8) ');}
function readingEndPinned(){
 return readingEnd?.version===readingRestoreVersion&&readingEnd.conversation===state.active;
}
function scrollEnd(){
 cancelReadingRestore();
 const intent=readingEnd={conversation:state.active,version:readingRestoreVersion};
 const align=()=>{
  if(readingEnd===intent&&readingEndPinned())$('reader').scrollTop=$('reader').scrollHeight;
 };
 align();
 requestAnimationFrame(()=>{align();requestAnimationFrame(()=>{align();if(readingEnd===intent&&!running)readingEnd=null;});});
}
function svgHtml(turn){
 // Lazy conversation bodies become available when their saved answer is first displayed.
 if(turn.answer && turn.answerHtml?.includes('<span data-inline-number="'))turn.answerHtml=restoreCachedFormulaMarkup(turn.answerHtml,turn.answer);
 if(answerHasContainers(turn.answer)&&turn.answerColumnVersion!==1){
  turn.answerHeadingVersion=1;turn.answerColumnVersion=1;
  return turn.answerHtml=renderSavedAnswer(turn.answer,turn.id+(turn.id.startsWith('sim-')?'-playback':''));
 }
 if(turn.answerHtml){if(turn.answerHeadingVersion!==1){turn.answerHtml=restoreAnswerHeadings(turn.answerHtml,turn.answer);turn.answerHeadingVersion=1;}return turn.answerHtml;}
 const bundled=BUNDLED_TURNS.find(t=>t.id===turn.id&&t.answer===turn.answer);if(bundled)return bundled.answerHtml;
 const source=[DATA.playback,...BUNDLED_TURNS].find(t=>t.answer===turn.answer);
 if(source)return source.answerHtml.replace(/id="([^"]+)"/g,(_,id)=>'id="'+turn.id+'-'+id+'"').replace(/data-block="([^"]+)"/g,(_,id)=>'data-block="'+turn.id+'-'+id+'"').replace(/href="#([^"]+)"/g,(_,id)=>'href="#'+turn.id+'-'+id+'"');
 if(!turn.answer)return '';turn.answerHeadingVersion=1;return turn.answerHtml=renderSavedAnswer(turn.answer,turn.id+(turn.id.startsWith('sim-')?'-playback':''));
}
const openActivityDetails=new Set();
function processTime(value,reference){
 const parse = raw => /^(\d{4}-\d\d-\d\d)[T ](\d\d:\d\d:\d\d)(?:\.\d+)?(Z|[+-]\d\d:\d\d)$/.exec(raw||'');
 const stamp=parse(value),sent=parse(reference)||stamp;
 if(!stamp)return value&&Number.isFinite(Date.parse(value))?time(value,true):'';
 const offset=zone=>zone==='Z'?0:(zone[0]==='-'?-1:1)*(Number(zone.slice(1,3))*60+Number(zone.slice(4,6)));
 const zone=offset(stamp[3]);
 if(zone!==offset(sent[3]))return stamp[1]+' ('+(zone>=0?'+':'')+Math.round(zone*100/60)/100+') '+stamp[2];
 const days=(Date.parse(stamp[1])-Date.parse(sent[1]))/86400000;
 return (days?(days>0?'+':'')+days+'d ':'')+stamp[2];
}
function activity(s,t,key){
 const details=s.details||s.text,hasDetails=/[\r\n]/.test(details)||details!==s.text,summary='<span>'+esc(s.text)+'</span>';
 const label=processTime(s.time,t.sentAt),stamp=label?'<time datetime="'+esc(s.time)+'">'+esc(label)+'</time>':'';
 if(!hasDetails&&!stamp)return '<div class="activity no-details"><div class="activity-summary">'+summary+'</div></div>';
 return '<details class="activity" data-activity-record="'+esc(key)+'"'+(openActivityDetails.has(key)?' open':'')+
  '><summary>'+summary+'</summary><div class="activity-body">'+(stamp?'<div class="activity-time">'+stamp+'</div>':'')+
  (hasDetails?'<template class="activity-source">'+esc(details)+'</template>':'')+'</div></details>';
}
function mountActivityCode(details){
 const mounted=details.querySelector('.activity-code textarea');
 if(mounted){mounted.onscroll();return;}
 const source=details.querySelector('.activity-source');if(!source)return;
 const text=source.content.textContent,rows=text.split(/\r\n|\r|\n/),lines=rows.length;
 const box=document.createElement('div');box.className='activity-code';
 const numbers=document.createElement('div');numbers.className='activity-numbers';numbers.setAttribute('aria-hidden','true');
 const labels=document.createElement('pre');labels.textContent=Array.from({length:lines},(_,i)=>i+1).join('\n');numbers.append(labels);
 const code=document.createElement('textarea');code.readOnly=true;code.wrap='off';code.spellcheck=false;code.value=text;code.setAttribute('aria-label','只读工具详情');
 code.addEventListener('focus',()=>{if(code.style.overflowX==='scroll'&&code.scrollLeft<8)code.scrollLeft=8;});
 code.addEventListener('keydown',event=>{
  if(!event.ctrlKey&&!event.metaKey&&!event.altKey&&(event.key==='Tab'||event.key==='Escape'))event.preventDefault();
 });
 const metrics=document.createElement('canvas').getContext('2d');
 code.onscroll=()=>{
  labels.style.transform='translateY(-'+code.scrollTop+'px)';
  const first=Math.floor(code.scrollTop/20),last=Math.ceil((code.scrollTop+304)/20);
  const style=getComputedStyle(code);metrics.font=style.font;
  const visible=rows.slice(first,last);
  const needed=Math.max(0,...visible.map(line=>metrics.measureText(line).width))+3;
  const wide=needed>code.clientWidth+0.5;
  code.style.overflowX=wide?'scroll':'hidden';
  box.style.height=Math.min(320,lines*20+16+(wide?12:0))+'px';
 };
 box.append(numbers,code);details.querySelector('.activity-body').append(box);
 code.onscroll();document.fonts?.ready.then(()=>{if(code.isConnected&&details.open)code.onscroll();});
}
const ICON_CLOSE='<svg class="icon" viewBox="0 0 20 20"><path d="M5 5L15 15M15 5L5 15"/></svg>';
const ICON_SEND='<svg class="icon" viewBox="0 0 20 20"><path d="M10 17V3M4 9L10 3L16 9"/></svg>';
let restoring=false,scrollTimer,readingRestoreVersion=0,readingEnd=null;
function readingPosition(){
 const area=$('reader'),top=area.getBoundingClientRect().top,rows=$('thread').children;
 let low=0,high=rows.length;
 while(low<high){
  const mid=(low+high)>>1;
  if(rows[mid].getBoundingClientRect().bottom<=top)low=mid+1;else high=mid;
 }
 const turn=rows[low];
 if(turn?.matches('.turn')){
  const y=turn.getBoundingClientRect().top;
  return {top:area.scrollTop,turnId:turn.id,turnOffset:Math.max(0,top-y)};
 }
 return {top:area.scrollTop,offset:0};
}
function saveReading(){clearTimeout(scrollTimer);if(!restoring&&!$('chat').hidden){current().reading=readingPosition();try{conversationStorage.savePosition(current());}catch{status("阅读位置暂未保存。");}}}
function readingTurnAnchor(id){
 if(!id)return null;
 const visible=$(id);
 if(visible?.matches('.turn'))return visible;
 const turns=current().turns,at=turns.findIndex(turn=>turn.id===id);
 if(at<0)return null;
 const representative=transcriptRows(turns).find(row=>row.compact&&at>=row.first&&at<=row.last);
 return representative?$(turns[representative.index].id):null;
}
function restoreReading(pos,version){
 if(version!==readingRestoreVersion)return;
 const area=$('reader');restoring=true;
 area.scrollTop=pos?.top??area.scrollHeight;
 const turn=readingTurnAnchor(pos?.turnId);
 if(turn){
  const inset=turn.classList.contains('collapsed-turn')?0:Math.max(0,pos.turnOffset||0);
  area.scrollTop+=turn.getBoundingClientRect().top-area.getBoundingClientRect().top+inset;
 }else if(pos?.anchor){
  const legacy=readingAnchor(pos.anchor);
  if(legacy?.getClientRects().length)area.scrollTop+=legacy.getBoundingClientRect().top-area.getBoundingClientRect().top-pos.offset;
 }
 requestAnimationFrame(()=>{
  if(version!==readingRestoreVersion)return;
  lastReaderBounds=area.getBoundingClientRect();readerRounding=0;restoring=false;positionEditor();
  if(turn?.id&&pos?.turnId!==turn.id)saveReading();
 });
}
function cancelReadingRestore(){readingRestoreVersion++;restoring=false;readingEnd=null;}
function queueReadingNavigation(navigate){
 cancelReadingRestore();
 const version=readingRestoreVersion;
 requestAnimationFrame(()=>{if(version===readingRestoreVersion)navigate();});
}
function scrollToReadingTarget(target,block){
 if(!target)return;
 cancelReadingRestore();
 // This navigation uses the current viewport, even if ResizeObserver has not delivered its new bounds yet.
 lastReaderBounds=readingViewport.getBoundingClientRect();readerRounding=0;chromeScrollOffset=null;
 target.scrollIntoView({block});
}
function turnAnnotations(t){
 const attachments=(t.request?.prototypeAttachments||[]).map(file=>({attachment:true,summary:file.name}));
 return [...(t.annotations||[]),...attachments].map((e,i)=>({...e,number:i+1}));
}
function questionHtml(t,index){
 const annotations=turnAnnotations(t),prompt=annotations.length?t.prompt||'':t.question;
 const question='<div class="question-text rich-text">'+renderRichText(prompt)+'</div>';
 if(!annotations.length)return question;
 const items=annotations.map(e=>{
  const id=esc(t.id),source=e.citation,attrs=' data-snapshot-turn="'+id+'" data-snapshot-number="'+e.number+'"';
  const destination=source?' href="#'+esc(source.rowId)+'" title="返回当前原文"':' href="#'+id+'-preview" aria-controls="'+id+'-preview" aria-expanded="false"';
  const link='<a class="sent-summary"'+destination+attrs+'>'+e.number+'. '+renderReferenceSummary(contextText(e)||e.summary||e.question)+'</a>';
  const changed=source&&window.turnRevision?.citationChanged(e,t.id)?'<button type="button" class="source-updated" title="查看批注时的版本" aria-haspopup="dialog"'+attrs+'>原文已更新</button>':'';
  return '<li>'+link+changed+(source&&e.question?'<div class="citation-comment">'+renderRichText(e.question)+'</div>':'')+'</li>';
 });
 const preview=annotations.some(e=>!e.citation)?'<section class="snapshot-preview" id="'+t.id+'-preview" hidden aria-label="原文预览"><div class="preview-heading"><span class="preview-label"></span><button data-close-preview="'+t.id+'" aria-label="关闭原文预览">'+ICON_CLOSE+'</button></div><div class="snapshot-scroll rich-text" tabindex="0"></div></section>':'';
 return question+'<ol class="sent-summaries" id="'+esc(t.id)+'-citations" data-question-citation="@question:'+(prompt.trim()?'1':'0')+'">'+items.join('')+'</ol>'+preview;
}
function snapshotHtml(e){
 const quote=e.preview?.kind==='image'?contextText(e):e.quote;
 return (quote?renderRichText(quote):'')+(e.sources||[]).map(source=>'<div class="preview-source">'+esc(source.file)+'</div>'+(/\.(?:md|tex)$/i.test(source.file)?renderRichText(source.text):'<pre><code>'+esc(source.text)+'</code></pre>')).join('')+(e.pdf||[]).map(p=>'<figure class="pdf-snapshot"><figcaption>PDF 第 '+esc(p.page)+' 页 · 圈选区域快照</figcaption><img class="zoomable-image" tabindex="0" role="button" aria-haspopup="dialog" alt="PDF 第 '+esc(p.page)+' 页圈选区域" src="data:image/png;base64,'+p.image+'"></figure>').join('');
}
function hideSnapshot(preview){preview.hidden=true;preview.querySelector('.snapshot-scroll').replaceChildren();delete preview.dataset.number;document.querySelectorAll('[aria-controls="'+preview.id+'"]').forEach(link=>link.setAttribute('aria-expanded','false'));}
function showSnapshot(link){
 const turn=current().turns.find(t=>t.id===link.dataset.snapshotTurn),number=Number(link.dataset.snapshotNumber),entry=turnAnnotations(turn).find(e=>e.number===number),preview=$(turn.id+'-preview');
 if(entry.citation){window.turnRevision.openCitation(entry,link.classList.contains('source-updated'),turn.id);return;}
 if(!preview.hidden&&preview.dataset.number===String(number)){hideSnapshot(preview);return;}
 document.querySelectorAll('.snapshot-preview:not([hidden])').forEach(hideSnapshot);
 preview.classList.toggle('attachment-preview',!!entry.attachment);
 preview.querySelector('.preview-label').textContent='原文 · '+number;
 preview.querySelector('.snapshot-scroll').innerHTML=entry.attachment?'':snapshotHtml(entry)||'<p class="muted">此条没有保存原文。</p>';
 preview.dataset.number=String(number);preview.hidden=false;link.setAttribute('aria-expanded','true');
 prepareReadingMath(preview);
 if(entry.attachment){link.focus({preventScroll:true});return;}
 queueReadingNavigation(()=>{scrollToReadingTarget(preview,'nearest');preview.querySelector('.snapshot-scroll').focus({preventScroll:true});});
}
function installImageViewer(){
 const dialog=$('image-viewer'),viewport=$('image-viewport'),preview=$('image-preview'),minimize=$('image-caption-minimize');
 let source=null,zoom=1,fitMode=true,minimizedReading=null;
 minimize.addEventListener('mousedown',event=>{if(event.button===0)event.preventDefault();});
 function scale(value,fitting=false){
  zoom=value;
  if(!preview.naturalWidth||!preview.naturalHeight)return;
  zoom=fitting?value:Math.max(.05,Math.min(8,value));preview.style.width=preview.naturalWidth*zoom+'px';preview.style.height=preview.naturalHeight*zoom+'px';
  $('image-scale').textContent=Math.round(zoom*100)+'%';
 }
 function fit(){
  if(!viewport.clientWidth||!viewport.clientHeight)return;
  const box=viewport.getBoundingClientRect?.();
  const width=box?.width||viewport.clientWidth,height=box?.height||viewport.clientHeight;
  scale(Math.min(1,Math.max(1,width-2)/preview.naturalWidth,Math.max(1,height-2)/preview.naturalHeight),true);
 }
 function restoreMinimizedReading(){
  dialog.removeAttribute('data-minimized');minimize.setAttribute('aria-label','最小化');
  if(fitMode)fit();
  if(minimizedReading){
   viewport.scrollLeft=minimizedReading.left;viewport.scrollTop=minimizedReading.top;
   (minimizedReading.focus||$('image-close')).focus({preventScroll:true});
   minimizedReading=null;
  }else $('image-close').focus({preventScroll:true});
 }
 function open(image){
  source=image;zoom=1;fitMode=true;preview.alt=image.alt;$('image-title').textContent=image.alt||'图片预览';$('image-scale').textContent='加载中';
  preview.style.width=preview.style.height='';preview.src=image.currentSrc||image.src;source.focus({preventScroll:true});dialog.showModal();$('image-close').focus();
  if(preview.complete&&preview.naturalWidth)fit();
 }
 preview.onload=()=>{if(dialog.open){if(fitMode)fit();else scale(zoom);}};preview.onerror=()=>{if(dialog.open)$('image-scale').textContent='图片加载失败';};
 document.addEventListener('click',event=>{
  const image=event.target.closest('.zoomable-image');
  if(image){event.preventDefault();if(typeof answerMarking==='undefined'||!answerMarking||!image.closest('.answer'))open(image);}
 });
 document.addEventListener('keydown',event=>{if((event.key==='Enter'||event.key===' ')&&event.target.matches('.zoomable-image')){event.preventDefault();if(!event.repeat)open(event.target);}});
 dialog.addEventListener('click',event=>{
  const id=event.target.closest('button')?.id;
  if(id==='image-close'||id==='image-caption-close')dialog.close();
  else if(id==='image-caption-maximize'){
   const maximized=dialog.toggleAttribute('data-maximized');
   $('image-caption-maximize').setAttribute('aria-label',maximized?'还原':'最大化');
   restoreMinimizedReading();
  }
  else if(id==='image-caption-minimize'){
   if(dialog.hasAttribute('data-minimized')){restoreMinimizedReading();return;}
   const focused=document.activeElement;
   minimizedReading={left:viewport.scrollLeft,top:viewport.scrollTop,
    focus:focused!==minimize&&dialog.contains(focused)?focused:null};
   dialog.setAttribute('data-minimized','');
   minimize.setAttribute('aria-label','还原最小化窗口');minimize.focus({preventScroll:true});
  }
  else if(id==='image-fit'){fitMode=true;fit();}
  else if(id==='image-actual'){fitMode=false;scale(1);}
  else if(id==='image-zoom-in'||id==='image-zoom-out'){fitMode=false;scale(zoom*(id==='image-zoom-in'?1.25:.8));}
 });
 dialog.addEventListener('keydown',event=>{
  if(event.key==='Tab'&&!dialog.hasAttribute('data-minimized')){
   const commands=['image-zoom-out','image-zoom-in','image-fit','image-actual','image-close'];
   const step=event.shiftKey?-1:1,index=commands.indexOf(document.activeElement?.id);
   event.preventDefault();$(commands[(index+step+commands.length)%commands.length]).focus();return;
  }
  if(!['+','=','-','−'].includes(event.key)||dialog.hasAttribute('data-minimized'))return;
  event.preventDefault();fitMode=false;scale(zoom*(['+','='].includes(event.key)?1.25:.8));
 });
 dialog.addEventListener('close',()=>{
  minimizedReading=null;
  dialog.removeAttribute('data-minimized');dialog.removeAttribute('data-maximized');
  $('image-caption-minimize').setAttribute('aria-label','最小化');$('image-caption-maximize').setAttribute('aria-label','最大化');
  preview.removeAttribute('src');if(source?.isConnected)source.focus({preventScroll:true});source=null;
 });
 window.addEventListener('resize',()=>{if(dialog.open&&fitMode)fit();});
}
function turnEnd(t){
 if(t.decision&&!t.decision.interrupted)return {incomplete:false,action:'等待你确认答案',at:null};
 const terminal=(t.segments||[]).findLast(s=>s.kind==='activity'&&/^(已停止[。.]|本轮未完成[:：]|公式排版检查通过\s*·\s*回放完成)/.test(s.text));
 const incomplete=typeof t.incomplete==='boolean'?t.incomplete:terminal?!terminal.text.startsWith('公式排版检查通过'):!t.answeredAt&&!t.answer;
 const reason=t.endReason||(terminal?.text.startsWith('已停止')?'user':'program');
 return {incomplete,at:(incomplete?t.endedAt||terminal?.time||t.answeredAt:t.answeredAt)||null,action:incomplete?(reason==='user'?'用户中止':'程序中止'):'答复'};
}
function pendingStatusHtml(job){
 return '<span class="thinking-label" role="status"><span class="pending-label-text">'+esc(job.pendingStatus||'等待 AI 响应')+'</span><span class="thinking-dot" aria-hidden="true"></span></span>';
}
function turnHtml(t,index=0,turns=[t]){
 const thinking=running?.turn.id===t.id,canFold=!thinking||t.decision?.confirmed,end=turnEnd(t);
 const order=(t.segments||[]).map((s,i)=>({s,key:t.id+'/'+(s.id||i)})).filter(({s})=>!isConnectionStatus(s));
 const final=order.findIndex(({s})=>s.kind==='final');
 const proof=order.findIndex(({s})=>s.kind==='activity'&&/^公式排版检查通过/.test(s.text));
 const boundary=final>=0?final:proof;
 const renderActivity=({s,key})=>activity(s,t,key);
 const before=boundary<0?order:order.slice(0,boundary);
 const after=boundary<0?[]:order.slice(boundary).filter(({s})=>s.kind==='activity');
 const processAfter=after.length?'<div class="process-log after-answer" aria-label="过程记录">'+after.map(renderActivity).join('')+'</div>':'';
 const process=before.map(item=>item.s.kind==='text'?'<div class="streaming-answer">'+esc(item.s.text)+'</div>':
  item.s.kind==='activity'?'<div class="process-log" aria-label="过程记录">'+renderActivity(item)+'</div>':'').join('');
 const sent='<div class="turn-time sent-time"'+(canFold?' data-turn-divider="'+t.id+'" data-toggle-turn="'+t.id+'" tabindex="0" role="button" title="双击收起本轮"':'')+'>'+(t.sentAt?'<time datetime="'+esc(t.sentAt)+'">'+esc(time(t.sentAt))+'</time>':'未记录')+' 发送</div>';
 const waiting=!thinking&&t.decision&&!t.decision.confirmed;
 const answerTime=thinking?pendingStatusHtml(running):waiting?turnDecision.footerHtml(t):'<span class="reply-stamp">'+(end.at?'<time datetime="'+esc(end.at)+'">'+esc(time(end.at))+'</time>':'未记录')+' '+end.action+'</span>';
 const canRetry=t.decision?.interrupted||(!t.decisions?.at(-1)?.cancelled&&end.incomplete&&turns.at(-1)?.id===t.id);
 const retry=!running&&canRetry?'<button class="retry-turn" data-retry-turn="'+t.id+'" aria-label="重试本轮">↻  重试</button>':'';
 const ordinal='<span class="turn-number" aria-label="第 '+(index+1)+' 轮">['+(index+1)+']</span>';
 const answerHtml=globalThis.turnRevision?.html(t)??svgHtml(t);
 const atAnswer=answerHtml&&!thinking&&!end.incomplete;
 const footer='<div class="turn-footer" id="'+t.id+'-divider"'+(canFold?' data-turn-divider="'+t.id+'" data-toggle-turn="'+t.id+'" tabindex="0" role="button" aria-expanded="true" aria-controls="'+t.id+'-segments" title="双击收起本轮，右键整理或查看编辑历史"':'')+'><div class="turn-time answer-time'+(waiting?' awaiting-decision':'')+'">'+answerTime+retry+'</div><div class="answer-divider" aria-hidden="true"></div></div>';
 return '<article class="turn'+(thinking?' turn-live':'')+'" id="'+t.id+'"><div class="question" tabindex="-1" id="'+t.id+'-question">'+(atAnswer?'':ordinal)+questionHtml(t,index)+'</div>'+sent+'<div class="segments" id="'+t.id+'-segments">'+process+(globalThis.turnDecision?.html(t)||'')+(answerHtml?'<div class="answer-start-divider">'+(atAnswer?ordinal:'')+'</div><div class="answer" tabindex="-1" data-turn="'+t.id+'">'+answerHtml+'</div>':'')+processAfter+'</div>'+footer+'</article>';
}
function transcriptRows(turns){
 const rows=[];
 const folded=i=>turns[i]?.collapsed&&(turns[i].id!==running?.turn.id||turns[i].decision?.confirmed);
 const foldGroup=i=>{
  const group=turns[i].foldGroup;
  return group&&(folded(i-1)&&turns[i-1].foldGroup===group||folded(i+1)&&turns[i+1].foldGroup===group)?group:'';
 };
 for(let i=0;i<turns.length;i++){
  if(!folded(i)){rows.push({index:i,folded:false});continue;}
  const first=i,group=foldGroup(i);
  while(folded(i+1)&&foldGroup(i+1)===group)i++;
  if(group&&i>first){rows.push({index:first,folded:true,first,last:i,compact:true});continue;}
  for(let index=first;index<=i;index++)
   rows.push({index,folded:true,first,last:i,hint:first<i&&(index===first||index===i)});
 }
 return rows;
}
function transcriptRowHtml(turns,row){
 const {index,folded,first,last,compact,hint}=row,turn=turns[index];
 if(!folded)return turnHtml(turn,index,turns);
 const id=esc(turn.id),begin=first+1,end=last+1;
 const label=compact?begin+(end===begin+1?', ':' ~ ')+end:String(index+1);
 const action=compact?'展开':'收纳';
 const button=compact||hint?'<button type="button" class="fold-run-hint" data-fold-run="'+(compact?'expand':'compact')+
  '" data-fold-first="'+esc(turns[first].id)+'" data-fold-last="'+esc(turns[last].id)+'" aria-label="'+action+'第 '+begin+' 至 '+end+
  ' 轮的折叠区间" title="双击'+action+'折叠区间">'+action+'</button>':'';
 const numberAction=compact?' data-fold-marker aria-label="展开第 '+begin+' 至 '+end+' 轮的折叠区间"':
  ' data-toggle-turn="'+id+'" aria-label="展开第 '+(index+1)+' 轮"';
 const number='<span class="fold-number" role="button" tabindex="0" aria-expanded="false"'+numberAction+'>['+label+']</span>';
 return '<article class="turn collapsed-turn'+(!compact&&index<last?' within-fold-run':'')+'" id="'+id+'"><div class="fold-line'+(button?' has-hint':'')+'" id="'+id+'-divider"'+
  (compact?' data-fold-run-line title="双击展开折叠区间"':' data-turn-divider="'+id+'" title="双击展开本轮"')+'>'+
  number+(button?'<span class="fold-track">'+button+'</span>':'')+'</div></article>';
}
function transcriptHtml(turns){
 return transcriptRows(turns).map(row=>transcriptRowHtml(turns,row)).join('');
}
function renderTurns(preserveReadingTurn=false){
 updateComposerAction();
 closeEquationPreview();
 const reader=$('reader'),pos=reader.scrollTop,revisionFocus=window.turnRevision?.focusState();
 const readingTurn=preserveReadingTurn===true?readingPosition().turnId:null;
 const readingTurnY=readingTurn?$(readingTurn).getBoundingClientRect().top:null;
 const focused=document.activeElement;
 const practiceFocus=window.turnDecision?.draftFocus(focused);
 const focusedAnswer=preserveReadingTurn===true&&focused?.matches('#thread .answer')?focused.dataset.turn:null;
 const selection=preserveReadingTurn===true&&!getSelection()?.isCollapsed?captureTranscriptSelection():null;
 const stoppedFooter=focused?.matches('.turn-footer') ? focused.id : null;
 const heading=focused?.matches('.heading-toggle') ? focused.dataset.section : null;
 const reference=focused?.matches('.same-turn-link') ? focused.dataset.revisionRef : null;
 const turns=current().turns;
 $('thread').style.setProperty('--extra-ordinals',Math.max(0,String(turns.length).length-2)*11+'px');
 $('thread').innerHTML=turns.length?transcriptHtml(turns):current().branchSource?branchOriginHtml(current().branchSource):'<div class="empty"><h2><span class="empty-title-latin">AI</span> <strong>对话</strong></h2><p>从一个问题，或一处圈点开始。</p><p>在 PDF 预览中右键选择 AI 圈点，然后选择需要讨论的位置；也可在 AI 回答中右键批注所选内容。</p></div>';
 if(!turns.length&&current().branchSource)mountReadingPictureFlow($('thread'));
 enhanceAnswers();fitOrdinaryAnswerTables($('thread'));addSameTurnLinks();window.alignReadingMedia?.($('thread'));fitBranchOriginTable($('thread'));alignReadingInk();alignPendingIndicator();reader.scrollTop=pos;window.turnRevision?.resume(revisionFocus);renderBubbles();window.refreshUserBookmarkMarkers?.();refreshReferenceClips();
 if(readingTurnY!==null&&$(readingTurn))reader.scrollTop+=$(readingTurn).getBoundingClientRect().top-readingTurnY;
 if(stoppedFooter)$(stoppedFooter)?.focus({preventScroll:true});
 else if(heading)$(heading)?.querySelector('.heading-toggle')?.focus({preventScroll:true});
 else if(reference)$('thread').querySelector('[data-revision-ref="'+CSS.escape(reference)+'"]')?.focus({preventScroll:true});
 else if(focusedAnswer)$(focusedAnswer)?.querySelector('.answer')?.focus({preventScroll:true});
 else window.turnDecision?.restoreDraftFocus(practiceFocus);
 if(selection)restoreTranscriptSelection(selection);
 if(searchQuery)refreshSearchMatches();
}
function sourceTextNodes(root){const walker=document.createTreeWalker(root,NodeFilter.SHOW_TEXT),nodes=[];while(walker.nextNode()){const node=walker.currentNode;if(!node.parentElement.closest('.same-turn-link,.heading-marker,.margin-notes,.math,svg'))nodes.push(node);}return nodes;}
function sourceText(root){return sourceTextNodes(root).map(node=>node.nodeValue).join('');}
function readingTableEndpoint(body,node,offset){
 const element=node.nodeType===Node.TEXT_NODE?node.parentElement:node;
 const cell=element?.closest('td,th'),table=cell?.closest('table');
 if(!table||!body.contains(table)||element.closest('.math,svg'))return null;
 const prefix=document.createRange();prefix.selectNodeContents(cell);prefix.setEnd(node,offset);
 const fragment=prefix.cloneContents();fragment.querySelectorAll('.same-turn-link,.heading-marker,.margin-notes,.math,svg').forEach(el=>el.remove());
 return {table:[...body.querySelectorAll('table')].indexOf(table),row:cell.parentElement.rowIndex,column:cell.cellIndex,
  offset:fragment.textContent.length};
}
function legacyTableEndpoint(turn,source){
 if(!Number.isInteger(source.endTextOffset)||!Number.isInteger(source.endMediaIndex))return null;
 const original=document.createElement('template');original.innerHTML=svgHtml(turn);
 const body=original.content.getElementById(source.endBlock||source.block)?.querySelector('.passage-body');
 if(!body)return null;
 const table=body.querySelectorAll('.math,img,table')[source.endMediaIndex];
 if(!table?.matches('table'))return null;
 let offset=source.endTextOffset;
 for(const node of sourceTextNodes(body)){
  if(offset<=node.length)return table.contains(node)?readingTableEndpoint(body,node,offset):null;
  offset-=node.length;
 }
 return null;
}
function revealRevisedTableEndpoint(turn,source,passage){
 if(!turn.readingRevisions?.length||source.preview?.kind==='formula')return false;
 const location=source.tableEndpoint||(source.preview?.kind==='table'?legacyTableEndpoint(turn,source):null);
 if(!location||![location.table,location.row,location.column,location.offset].every(n=>Number.isSafeInteger(n)&&n>=0))return false;
 const table=passage?.querySelectorAll('.passage-body table')[location.table];
 const cell=table?.rows[location.row]?.cells[location.column],wrap=cell?.closest('.table-wrap');
 if(!wrap)return false;
 const nodes=sourceTextNodes(cell);
 let offset=location.offset,node;
 for(const candidate of nodes){
  node=candidate;
  if(offset<=candidate.length)break;
  offset-=candidate.length;
  // Clamp an endpoint in text that the new draft shortened.
  if(candidate===nodes.at(-1))offset=candidate.length;
 }
 if(!node)return false;
 // Do not leave a caret in the middle of a surrogate pair or composed glyph.
 const value=node.nodeValue;
 if(typeof Intl.Segmenter==='function'&&offset<value.length){
  offset=new Intl.Segmenter(undefined,{granularity:'grapheme'}).segment(value).containing(offset)?.index??offset;
 }
 const range=document.createRange();range.setStart(node,offset);range.collapse(true);
 const area=$('reader');
 cancelReadingRestore();lastReaderBounds=area.getBoundingClientRect();readerRounding=0;chromeScrollOffset=null;
 const caret=range.getBoundingClientRect(),clip=wrap.getBoundingClientRect();
 if(caret.left<clip.left+4)wrap.scrollLeft+=caret.left-clip.left-4;
 else if(caret.right>clip.right-4)wrap.scrollLeft+=caret.right-clip.right+4;
 area.scrollTop+=caret.top-lastReaderBounds.top-lastReaderBounds.height/2;
 getSelection()?.collapse(node,offset);
 return true;
}
function branchSourceMedia(source,body){
 if(!body)return null;
 if(Number.isInteger(source.endMediaIndex))return body.querySelectorAll('.math,img,table')[source.endMediaIndex]||null;
 // Older formula selections saved an offset among the caption's text nodes.
 const tex=source.preview?.tex;
 if(!source.preview?.display||!tex)return null;
 const quote=String(source.quote||'').trim();
 if(!quote.startsWith('$$')||!quote.endsWith('$$')||quote.slice(2,-2).trim()!==tex.trim())return null;
 const matches=Array.from(body.querySelectorAll('.equation > .math')).filter(item=>item.dataset.tex===tex);
 return matches.length===1?matches[0]:null;
}
function addSameTurnLinks(){
 const turns=current().turns,positions=new Map(),branchTables=new Set(),branchButtons=[];
 const incoming=turns.flatMap((turn,index)=>(turn.request?.annotations||turn.annotations||[]).map((entry,i)=>({turn,index,entry,key:'turn:'+turn.id+':'+(entry.id||i)})));
 for(const c of state.conversations)if(c.branchSource?.parentId===current().id)incoming.push({child:c,entry:c.branchSource,key:'branch:'+c.id});
 if(!incoming.length)return;
 const placed=new Set(Array.from($('thread').querySelectorAll('[data-revision-ref]'),el=>el.dataset.revisionRef));
 for(const spec of incoming){
  const {entry,turn,index,child,key}=spec;
  if(placed.has(key))continue;
  const id=entry.endBlock||entry.block,source=entry.block&&$(entry.block),end=id&&$(id);if(!source||!end||source.closest('.answer')!==end.closest('.answer'))continue;
  const sourceIndex=turns.findIndex(t=>t.id===source.closest('.answer')?.dataset.turn);if(sourceIndex<0||(!child&&sourceIndex>=index))continue;
  const body=end.querySelector('.passage-body');if(!body)continue;
  const media=branchSourceMedia(entry,body);
  if(media){if(!positions.has(id))positions.set(id,[]);positions.get(id).push({media,...spec});continue;}
  if(Number.isInteger(entry.endMediaIndex))continue;
  const text=sourceText(body);let offset=entry.endTextOffset;
  if(!Number.isInteger(offset)){const quote=String(entry.quote||'').trim();if(!quote||source!==end)continue;
   const matches=[...body.querySelectorAll('.math,img,table')].filter(media=>(media.matches('img')?media.alt:serialize(media).trim())===quote);
   if(matches.length===1){if(!positions.has(id))positions.set(id,[]);positions.get(id).push({media:matches[0],...spec});continue;}
   const at=text.indexOf(quote);if(at<0||text.indexOf(quote,at+1)>=0)continue;offset=at+quote.length;}
  if(offset<0||offset>text.length)continue;if(!positions.has(id))positions.set(id,[]);positions.get(id).push({offset,...spec});
 }
 for(const [id,links] of positions){const body=$(id)?.querySelector('.passage-body');if(!body)continue;links.sort((a,b)=>(b.offset??-1)-(a.offset??-1)||b.index-a.index);
  let formulaLinks;
  for(const item of links){let n=item.offset,target=null;if(!item.media){for(const node of sourceTextNodes(body)){if(n<=node.length){target=node;break;}n-=node.length;}if(!target)continue;}
   const link=document.createElement('button');link.type='button';link.className='same-turn-link';link.dataset.revisionRef=item.key;link.dataset.sourceBlock=id;if(item.media)link.dataset.sourceMedia=[...body.querySelectorAll('.math,img,table')].indexOf(item.media);else link.dataset.sourceOffset=item.offset;if(item.child){link.dataset.openChild=item.child.id;link.title=item.child.title;}else{link.dataset.openTurn=item.turn.id;link.title='['+(item.index+1)+']';link.setAttribute('aria-label','追问：'+link.title);}
   const icon=document.createElement('span');icon.className='reading-bubble';icon.textContent=window.readingChatBubble||'🗨️';
   if(item.child){
    const label=document.createElement('span');
    const title=link.title.endsWith(' ')?link.title.replace(/ +$/,spaces=>'\u00a0'.repeat(spaces.length)):link.title;
    label.append(icon,' '+title);link.append(label);link.setAttribute('aria-label','追问：'+link.title);
   }
   else link.append(icon,' ['+(item.index+1)+']');
   if(item.media){
    if(item.media.matches('.equation > .math')){
     const row=item.media.parentElement;
     formulaLinks??=new Map();
     if(!formulaLinks.has(row)){
      const group=document.createElement('div');group.className='formula-links';row.after(group);formulaLinks.set(row,group);
     }
     formulaLinks.get(row).append(link);
    }else item.media.after(link);
   }else{const tail=target.splitText(n);tail.parentNode.insertBefore(link,tail);}
   if(item.child){branchButtons.push(link);const table=link.closest('table');if(table)branchTables.add(table);}
  }
 }
 for(const table of branchTables)if(!table.classList.contains('ordinary-answer-table'))fitInlineBranchTable(table);
 fitInlineBranchButtons(branchButtons);
}
function fitInlineBranchButtons(buttons=$('thread').querySelectorAll('.same-turn-link[data-open-child]')){
 for(const button of buttons)button.style.width='';
 const range=document.createRange();
 const widths=[...buttons].map(button=>{
  const label=button.firstElementChild;if(!label)return 0;
  const layout=label.getBoundingClientRect();range.selectNodeContents(label);
  return Math.min(layout.width,Math.max(0,...Array.from(range.getClientRects(),r=>r.right-layout.left)));
 });
 let i=0;
 for(const button of buttons){const width=widths[i++];if(width>0)button.style.width=(Math.ceil(width*64)/64)+'px';}
}
let readingTableMeasure;
function tableColumnMeasure(table){
 const style=getComputedStyle(table),measure=readingTableMeasure||=document.createElement('canvas').getContext('2d');
 measure.font=style.fontSize+' '+style.fontFamily;
 return measure;
}
function fitOrdinaryAnswerTables(root){
 for(const table of root.querySelectorAll('.answer .table-wrap > table')){
  if(table.querySelector('img,input,textarea,select,[contenteditable]'))continue;
  table.classList.add('ordinary-answer-table');
  fitInlineBranchTable(table);
 }
}
function fitInlineBranchTable(table){
 // In the original, branches are added only after its source columns have been measured.
 const rows=[...table.rows],count=Math.max(0,...rows.map(r=>r.cells.length));
 if(!count)return;
 const measure=tableColumnMeasure(table),widths=Array(count).fill(80),hasFormulas=!!table.querySelector('.math');
 const embedSpace=hasFormulas?measure.measureText(' ').width:0;
 for(const row of rows)for(const [i,cell] of [...row.cells].entries()){
  const formulas=hasFormulas?cell.querySelectorAll('.math'):null,text=sourceText(cell);
  let advance=measure.measureText(formulas?.length?text:text.trim()).width,widest=0;
  if(formulas)for(const formula of formulas){
   const chunks=[...formula.querySelectorAll('.math-chunk')];
   for(const piece of chunks.length?chunks:[formula]){
    const width=piece.getBoundingClientRect().width;
    advance+=width+embedSpace;widest=Math.max(widest,width);
   }
  }
  widths[i]=Math.max(widths[i],Math.min(360,advance+18),widest+18);
 }
 const total=widths.reduce((a,b)=>a+b,0);
 let columns=table.querySelector(':scope > colgroup.inline-branch-columns');
 if(!columns){columns=document.createElement('colgroup');columns.className='inline-branch-columns';table.prepend(columns);}
 columns.replaceChildren(...widths.map(width=>{const column=document.createElement('col');column.style.width=(width*100/total)+'%';return column;}));
 table.classList.add('inline-branch-table');table.style.minWidth='max(100%, '+total+'px)';
}
const readingListProjectionCache=new WeakMap();
const minimumColumnShellWidth=621; // 629 px pane minus the shell’s 8 px leading margin.
function wideReadingColumns(element){
 return (element.closest('.reading-shell')?.getBoundingClientRect().width??0)>=minimumColumnShellWidth;
}
function columnBodyBlocks(group){
 const result=[];
 for(const cell of group.children)for(const block of cell.children){
  if(block.matches('[data-reading-columns]'))result.push(...columnBodyBlocks(block));
  else result.push(block);
 }
 return result;
}
function enhanceAnswers(scope=document){
 prepareReadingMath(scope);
 scope.querySelectorAll('.math').forEach(m=>m.removeAttribute('tabindex'));
 scope.querySelectorAll('.answer code').forEach(code=>{
  if(code.closest('pre'))return;
  if(code.closest('.passage-body > p')&&!code.parentElement.matches('.code-flow')){
   const flow=document.createElement('span');flow.className='code-flow';
   code.replaceWith(flow);flow.append(code);
  }
  const turn=current().turns.find(t=>t.id===code.closest('.answer').dataset.turn);
  if(!turn)return;
  const text=code.textContent,reference=parseSourceReference(text);
  const bundled=BUNDLED_TURNS.some(t=>t.id===turn.id&&t.answer===turn.answer);
  if(!reference||!bundled&&!Object.keys(DATA.sourceFiles).some(file=>file===reference.path||file.split('/').at(-1)===reference.path))return;
  const button=document.createElement('button');button.className='file-link';button.dataset.file=text;
  button.textContent=text;button.title='打开当前项目源码';code.replaceChildren(button);
 });
 const answerNumbers=new Map();
 scope.querySelectorAll('.answer').forEach(answer=>{
  prepareReadingLayout(answer);const index=current().turns.findIndex(t=>t.id===answer.dataset.turn),t=current().turns[index],numbers=answerNumbers.get(answer.dataset.turn)||[0,0,0,0,0,0];answerNumbers.set(answer.dataset.turn,numbers);let hiding=[];
  if(t?.answer&&!t.readingRevisions?.length){
   let projection=readingListProjectionCache.get(t);
   if(projection?.source!==t.answer){
    projection={source:t.answer,structure:answerListProjection(t.answer)};readingListProjectionCache.set(t,projection);
   }
   if(projection.structure)applyReadingListProjection(answer,projection.structure);
  }
  for(const p of answer.querySelectorAll(':scope>.passage')){
   const columns=p.querySelector(':scope > .passage-body > [data-reading-columns]');
   if(columns){
    const wide=wideReadingColumns(p);
    p.hidden=!!hiding.length&&wide;
    const ids=new Map([...columns.querySelectorAll('h1,h2,h3,h4,h5,h6')].map((heading,i)=>[heading,p.id+'-column-heading-'+i]));
    if(wide){
     for(const [heading,id] of ids){
      if(heading.closest('.reading-column-extra'))continue;
      heading.id=id;
      heading.innerHTML=numberLabel(heading);
     }
    }else{
     for(const block of columnBodyBlocks(columns)){
      const level=/^H[1-6]$/.test(block.tagName)?Number(block.tagName.slice(1)):0;
      if(!level){block.hidden=!!hiding.length;continue;}
      hiding=hiding.filter(x=>x<level);
      block.hidden=!!hiding.length;
      block.id=ids.get(block);
      const collapsed=!!t.sections?.[block.id];
      const toggle=document.createElement('span');toggle.className='heading-toggle';toggle.dataset.section=block.id;
      toggle.tabIndex=-1;toggle.setAttribute('role','link');toggle.setAttribute('aria-expanded',String(!collapsed));
      toggle.innerHTML=numberLabel(block)+(collapsed?'<span class="heading-collapsed">（已折叠）</span>':'');
      block.replaceChildren(toggle);
      if(collapsed)hiding.push(level);
     }
    }
    continue;
   }
   const headings=[...p.querySelectorAll('h1,h2,h3,h4,h5,h6')],h=headings[0];
   if(!h){p.hidden=!!hiding.length||p.dataset.readingHidden==='true';continue;}
   const level=Number(h.tagName.slice(1));hiding=hiding.filter(x=>x<level);p.hidden=!!hiding.length||p.dataset.readingHidden==='true';
   let firstLabel;
   for(const heading of headings){const label=numberLabel(heading);if(heading===h)firstLabel=label;else heading.innerHTML=label;}
   const collapsed=!!t.sections?.[p.id],b=document.createElement('span');b.className='heading-toggle';b.dataset.section=p.id;
   b.tabIndex=-1;b.setAttribute('role','link');b.setAttribute('aria-expanded',String(!collapsed));
   b.innerHTML=firstLabel+(collapsed?'<span class="heading-collapsed">（已折叠）</span>':'');h.replaceChildren(b);if(collapsed)hiding.push(level);
  }
  function numberLabel(heading){
   const depth=Number(heading.tagName.slice(1));numbers[depth-1]++;numbers.fill(0,depth);
   return '<span class="heading-marker" aria-hidden="true">['+(index+1)+':'+numbers.slice(0,depth).join('.')+']</span><span class="heading-label">'+heading.innerHTML+'</span>';
  }
 });
}
function isConnectionStatus(segment){return /^(request-state-|network-retry$)/.test(segment.id||'')||/^(已连接 AI|正在连接 AI|正在准备请求)(?:$| ·)/.test(segment.text||'');}
function setPendingStatus(job,text){job.pendingStatus=text;if(running===job){const label=$(job.turn.id+'-divider')?.querySelector('.pending-label-text');if(label){label.textContent=text;alignPendingIndicator();}}}
let pendingIndicatorContext;
function alignPendingIndicator(){
 for(const status of document.querySelectorAll('.thinking-label')){
  const label=status.querySelector('.pending-label-text'),dot=status.querySelector('.thinking-dot');if(!label?.firstChild||!dot)continue;
  const style=getComputedStyle(label),ctx=pendingIndicatorContext??=document.createElement('canvas').getContext('2d');ctx.font=style.font||[style.fontStyle,style.fontWeight,style.fontSize,style.fontFamily].join(' ');const metrics=ctx.measureText(label.textContent);
  const row=status.closest('.awaiting-decision')?status.getBoundingClientRect():status.closest('.answer-time').getBoundingClientRect(),box=dot.getBoundingClientRect(),transform=getComputedStyle(dot).transform;
  const previous=transform==='none'?0:new DOMMatrixReadOnly(transform).m42;
  const baseline=row.top+Math.max(0,row.height-26.5)+20.893;
  dot.style.transform='translateY('+(previous+baseline+(metrics.actualBoundingBoxDescent-metrics.actualBoundingBoxAscent)/2-box.top-box.height/2)+'px)';
 }
}
// The retry row wraps the entire timestamp as one item, sized to its longest line.
function fitRetryStamps(scope){
 for(const retry of scope.querySelectorAll('.answer-time > .retry-turn')){
  const stamp=retry.previousElementSibling;
  if(!stamp?.matches('.reply-stamp'))continue;
  stamp.style.removeProperty('width');
  if(stamp.getBoundingClientRect().height<=26.5)continue;
  const range=document.createRange();
  range.selectNodeContents(stamp);
  stamp.style.width=range.getBoundingClientRect().width+'px';
 }
}
function alignReadingInk(headingsChanged=true,scope=document){
 fitRetryStamps(scope);
 const questions=[...scope.querySelectorAll('.question')],headings=headingsChanged?[...scope.querySelectorAll('.heading-label')]:[];
 if(!questions.length&&!headings.length)return;
 const canvas=document.createElement('canvas'),ctx=canvas.getContext('2d');
 const metrics=alignReadingInk.metrics||(alignReadingInk.metrics=new Map());
 const measure=(text,style,font)=>{font=font||style.font||[style.fontStyle,style.fontWeight,style.fontSize,style.fontFamily].join(' ');const key=font+'\n'+text;if(metrics.has(key))return metrics.get(key);ctx.font=font;const value=ctx.measureText(text);if(metrics.size>=512)metrics.clear();metrics.set(key,value);return value;};
 const axis=m=>(m.actualBoundingBoxDescent-m.actualBoundingBoxAscent)/2;
 const inkCanvas=headings.length?document.createElement('canvas'):null,inkContext=inkCanvas?.getContext('2d',{willReadFrequently:true}),inkCache=alignReadingInk.inkCache||(alignReadingInk.inkCache=new Map()),axisCache=alignReadingInk.axisCache||(alignReadingInk.axisCache=new Map());
 const ink=(text,style)=>{const font=style.font||[style.fontStyle,style.fontWeight,style.fontSize,style.fontFamily].join(' '),axisKey=font+'\n'+text.slice(0,64);if(axisCache.has(axisKey))return axisCache.get(axisKey);let weight=0,moment=0,count=0;
  for(const char of text){if(count++>=64)break;if(!char.trim())continue;const key=font+'\n'+char;let glyph=inkCache.get(key);
   if(!glyph){const bounds=measure(char,style,font),left=Math.max(0,bounds.actualBoundingBoxLeft),right=Math.max(0,bounds.actualBoundingBoxRight),ascent=Math.max(0,bounds.actualBoundingBoxAscent),descent=Math.max(0,bounds.actualBoundingBoxDescent),scale=2,baseline=2+ascent;
    if(!inkContext||!Number.isFinite(left+right+ascent+descent)||left+right===0||ascent+descent===0)glyph={weight:1,moment:axis(bounds)};
    else{inkCanvas.width=Math.max(1,Math.ceil((left+right+4)*scale));inkCanvas.height=Math.max(1,Math.ceil((ascent+descent+4)*scale));inkContext.setTransform(scale,0,0,scale,0,0);inkContext.font=font;inkContext.fillStyle='#fff';inkContext.fillText(char,2+left,baseline);const pixels=inkContext.getImageData(0,0,inkCanvas.width,inkCanvas.height).data;let area=0,sum=0;for(let y=0;y<inkCanvas.height;y++)for(let x=0;x<inkCanvas.width;x++){const alpha=pixels[(y*inkCanvas.width+x)*4+3];area+=alpha;sum+=alpha*((y+.5)/scale-baseline);}glyph=area?{weight:area,moment:sum}:{weight:1,moment:axis(bounds)};}
    if(inkCache.size>=1024)inkCache.clear();inkCache.set(key,glyph);
   }weight+=glyph.weight;moment+=glyph.moment;
  }const value=weight?moment/weight:axis(measure(text,style,font));if(axisCache.size>=512)axisCache.clear();axisCache.set(axisKey,value);return value;
 };
 const ordinalEdits=[],headingEdits=[],headingStyles=new WeakMap();
 for(const label of headings){
  const marker=label.previousElementSibling;if(!marker?.classList.contains('heading-marker'))continue;
  let node=label.firstChild;if(!node||node.nodeType!==Node.TEXT_NODE||!node.textContent.trimStart()){
   const walker=document.createTreeWalker(label,NodeFilter.SHOW_TEXT);node=null;let candidate;
   while((candidate=walker.nextNode()))if(candidate.textContent.trimStart()&&!candidate.parentElement.closest('.math,svg')){node=candidate;break;}
  }
  if(!node)continue;
  const scope=label.closest('.answer')||label,styles=headingStyles.get(scope)||{body:getComputedStyle(label)};headingStyles.set(scope,styles);
  const bodyStyle=node.parentElement===label?styles.body:getComputedStyle(node.parentElement);
  const text=node.textContent.trimStart();headingEdits.push(marker,ink(text,bodyStyle)-ink(marker.textContent,styles.body));
 }
 for(const question of questions){
  const number=question.querySelector('.turn-number');if(!number||!question.getClientRects().length)continue;
  const walker=document.createTreeWalker(question,NodeFilter.SHOW_TEXT),range=document.createRange();let node,top=null,inkTop=Infinity,inkBottom=-Infinity;
  while((node=walker.nextNode())){
   if(!node.textContent.trim()||node.parentElement.closest('.turn-number,.math'))continue;
   range.selectNodeContents(node);const rect=range.getClientRects()[0];if(!rect)continue;if(top===null)top=rect.top;if(rect.top>top+2)break;
   let lo=1,hi=node.length;while(lo<hi){const mid=Math.ceil((lo+hi)/2);range.setStart(node,mid-1);range.setEnd(node,mid);if(range.getBoundingClientRect().top<=top+2)lo=mid;else hi=mid-1;}
   const style=getComputedStyle(node.parentElement),m=measure(node.textContent.slice(0,lo),style),baseline=rect.top+m.fontBoundingBoxAscent;
   inkTop=Math.min(inkTop,baseline-m.actualBoundingBoxAscent);inkBottom=Math.max(inkBottom,baseline+m.actualBoundingBoxDescent);
  }
  if(Number.isFinite(inkTop)){
   const style=getComputedStyle(number),m=measure(number.textContent,style),rect=number.getBoundingClientRect(),previous=style.transform==='none'?0:new DOMMatrixReadOnly(style.transform).m42,baseline=rect.top-previous+(parseFloat(style.lineHeight)-m.fontBoundingBoxAscent-m.fontBoundingBoxDescent)/2+m.fontBoundingBoxAscent;
   ordinalEdits.push(()=>{number.style.transform='translateY('+((inkTop+inkBottom)/2-baseline-axis(m))+'px)';});
  }
 }
 for(let i=0;i<headingEdits.length;i+=2)headingEdits[i].style.transform='translateY('+headingEdits[i+1]+'px)';
 ordinalEdits.forEach(apply=>apply());
}
function toggleTurn(t,control){
 const turns=current().turns,index=turns.indexOf(t);
 if(index<0||running?.turn.id===t.id&&!t.decision?.confirmed)return;
 const expanding=t.collapsed;
 const offset=(control.closest('.fold-line')||control).getBoundingClientRect().top;
 let first=index;
 if(expanding)revealFoldedTurn(t);
 else{
  const left=turns[index-1],right=turns[index+1];
  const upper=left?.collapsed&&left.foldGroup&&turns[index-2]?.collapsed&&turns[index-2].foldGroup===left.foldGroup?left.foldGroup:null;
  const lower=right?.collapsed&&right.foldGroup&&turns[index+2]?.collapsed&&turns[index+2].foldGroup===right.foldGroup?right.foldGroup:null;
  t.collapsed=true;delete t.foldGroup;
  if(upper||lower)t.foldGroup=upper||lower;
  if(upper&&lower&&upper!==lower)
   for(let i=index+1;turns[i]?.collapsed&&turns[i].foldGroup===lower;i++)turns[i].foldGroup=upper;
  while(t.foldGroup&&turns[first-1]?.collapsed&&turns[first-1].foldGroup===t.foldGroup)first--;
  persist(current());
 }
 cancelReadingRestore();renderTurns();
 const anchor=expanding?$(t.id+'-question'):$(turns[first].id+'-divider');
 const row=expanding&&!anchor.parentElement.classList.contains('turn-live')?anchor.parentElement:anchor;
 $('reader').scrollTop+=row.getBoundingClientRect().top-offset;
 saveReading();
 return expanding?anchor.nextElementSibling:anchor.querySelector(t.foldGroup?'.fold-run-hint':'.fold-number');
}
function revealFoldedTurn(turn,turns=current().turns){
 if(!turn.collapsed)return false;
 const group=turn.foldGroup,index=turns.indexOf(turn);
 if(group&&index>=0){
  let first=index,last=index;
  const matches=i=>turns[i]?.collapsed&&turns[i].foldGroup===group;
  while(matches(first-1))first--;
  while(matches(last+1))last++;
  for(let i=first;i<=last;i++)delete turns[i].foldGroup;
 }
 turn.collapsed=false;
 persist(turns===current().turns?current():undefined);
 return true;
}
function changeFoldRun(control,restoreFocus){
 const turns=current().turns,first=turns.findIndex(t=>t.id===control.dataset.foldFirst),last=turns.findIndex(t=>t.id===control.dataset.foldLast);
 if(first<0||last<=first)return;
 const compact=control.dataset.foldRun==='compact';
 const group=compact?crypto.randomUUID():null;
 const row=control.closest('.fold-line'),y=row.getBoundingClientRect().top;
 const reader=$('reader'),pos=reader.scrollTop;
 for(let i=first;i<=last;i++){if(compact)turns[i].foldGroup=group;else delete turns[i].foldGroup;}
 const rows=transcriptRows(turns);
 const changed=rows.find(item=>item.index===first);
 const start=changed.first,end=changed.last;
 cancelReadingRestore();
 const fragment=document.createElement('template');
 fragment.innerHTML=rows.filter(info=>info.index>=start&&info.index<=end).map(info=>transcriptRowHtml(turns,info)).join('');
 const anchor=$(turns[start].id);
 for(let i=start+1;i<=end;i++)$(turns[i].id)?.remove();
 anchor.replaceWith(fragment.content);
 const replacement=$(turns[first].id+'-divider');
 reader.scrollTop=pos;
 reader.scrollTop+=replacement.getBoundingClientRect().top-y;
 if(restoreFocus)(replacement.querySelector('.fold-run-hint')||replacement.querySelector('.fold-number'))?.focus({preventScroll:true});
 persist(current());saveReading();
}

function parseSourceReference(label){
 const match=/^([\p{L}\p{M}\p{Nd}\p{Pc}./\\ -]+\.(?:tex|md))(?::(\p{Nd}+)(?:[–—-]\p{Nd}+)?)?$/u.exec(label);
 if(!match||match[0]!==label)return null;
 const line=Number(match[2]);
 return {path:match[1].replaceAll('\\','/'),line:Number.isInteger(line)&&line<=2147483647?line:null};
}
function openSource(ref){
 const parsed=parseSourceReference(ref);if(!parsed)return;
 const matches=Object.keys(DATA.sourceFiles).filter(file=>file===parsed.path||file.split('/').at(-1)===parsed.path);
 if(matches.length!==1){status(matches.length?'存在同名源码，请使用项目内完整相对路径。':'当前项目未找到：'+parsed.path);return;}
 const lines=DATA.sourceFiles[matches[0]].split('\n'),line=parsed.line===null?null:Math.min(Math.max(parsed.line,1),lines.length);
 openChatSourcePreview('当前项目源码 · '+ref,lines,line,matches[0]);
}

function contextText(e){if(e.preview?.kind==='image')return e.preview.alt||e.preview.surrounding||'图片（无文字说明）';return e.quote||(e.sources||[]).map(s=>s.text).join('\n')||(e.pdf?.length?'PDF 圈选快照 · '+e.title:'');}
function branchOriginEntry(entry){return !!(entry.sourceLocked||entry.isBranchOrigin);}
function pendingReference(conversation,entry){return !branchOriginEntry(entry)||!(conversation.lastSentAt||conversation.turns.length);}
$('entries').addEventListener('keydown',event=>{
 const source=event.target.closest('.reference-original');
 if(!source||event.altKey||event.shiftKey)return;
 if(!event.metaKey&&['Home','End','PageUp','PageDown'].includes(event.key)){
  event.preventDefault();
  if(event.ctrlKey&&event.key.startsWith('Page')){
   const style=getComputedStyle(source);
   const height=source.clientHeight-parseFloat(style.paddingTop)-parseFloat(style.paddingBottom);
   source.scrollTop+=(event.key==='PageDown'?1:-1)*height;
  }
  return;
 }
 if(event.key==='Enter'){event.preventDefault();return;}
 if(!(event.ctrlKey||event.metaKey))return;
 const key=event.key.toLowerCase();
 if(key==='x'||key==='v'){event.preventDefault();return;}
 if(key==='c'){
  const selection=getSelection();
  if(selection.isCollapsed||!source.contains(selection.anchorNode)||!source.contains(selection.focusNode))event.preventDefault();
  return;
 }
 if(key!=='a')return;
 event.preventDefault();
 getSelection().selectAllChildren(source);
});
function referenceContextHtml(entry){
 const preview=branchOriginEntry(entry)?current().branchSource?.preview:entry.preview;
 const number=String(preview?.number||'').trim();
 const fallback=number?'公式 '+(number.startsWith('(')?number:'('+number+')'):preview?.surrounding||entry.quote;
 const content=preview?.kind==='formula'&&preview.tex
  ?'<div class="reference-formula" data-fallback="'+esc(fallback)+'">'+renderRevisionFormula({tex:preview.tex,display:true,raw:'$$'+preview.tex+'$$'})+'</div>'
  :'<div class="branch-reference-excerpt">'+esc(preview?.kind==='image'?contextText(entry):entry.quote||'')+'</div>';
 const sources=(entry.sources||[]).map(source=>'<div class="reference-caption">'+esc(source.file)+'</div><div class="reference-original" role="textbox" aria-readonly="true" tabindex="0">'+esc(source.text)+'</div>').join('');
 const pages=(entry.pdf||[]).map(p=>'<div class="reference-caption">PDF 第 '+esc(p.page)+' 页</div>'+(p.image?'<img class="zoomable-image pdf-region" role="button" tabindex="0" draggable="false" aria-haspopup="dialog" aria-label="查看图片 · PDF 第 '+esc(p.page)+' 页圈选区域" alt="PDF 第 '+esc(p.page)+' 页圈选区域" src="data:image/png;base64,'+esc(p.image)+'">':'')).join('');
 return [content,sources,pages].map(html=>'<div tabindex="0">'+html+'</div>').join('')+
  '<div class="branch-reference-state">'+esc(entry.state||'待提交')+'</div>';
}
function fitReferenceFormulas(root){
 for(const box of root.querySelectorAll('.reference-formula')){
  const formula=box.querySelector('.math');
  if(!formula?.getClientRects().length)continue;
  const size=formula.getBoundingClientRect();
  box.title=formula.dataset.tex||'';
  if(size.width>360||size.height>64||formula.querySelector('.render-fallback')){
   box.textContent=box.dataset.fallback;
   box.className='branch-reference-excerpt';
  }
 }
}
// WPF numbers the shared pending list before filtering out attachment-only items.
// Older drafts lack attachment positions, so their existing reference numbers come first.
function numberPending(c){
 const files=c.prototypeAttachments||[];
 if(!files.length){
  c.entries.forEach((e,i)=>e.number=i+1);
 }else{
  const pending=[...c.entries,...files];
  pending.sort((a,b)=>(a.number??Infinity)-(b.number??Infinity));
  pending.forEach((item,i)=>item.number=i+1);
 }
 c.next=c.entries.length+files.length+1;
}
function appendAttachments(c,files){
 const previous=c.prototypeAttachments;
 numberPending(c);
 c.prototypeAttachments=[...(previous||[]),...files];
 numberPending(c);
 if(persist())return true;
 c.prototypeAttachments=previous;
 numberPending(c);
 return false;
}
let entriesOwner;
for(const popup of document.querySelectorAll('.composer-items')){
 const action='button:not(.entry-context-preview)';
 popup.addEventListener('pointerdown',event=>{
  const button=event.target.closest(action);
  if(!button||event.button!==0||button.disabled)return;
  button.classList.add('items-held');
  const release=()=>{
   button.classList.remove('items-held');
   for(const type of ['pointerup','pointercancel','blur'])window.removeEventListener(type,release,type!=='blur');
  };
  for(const type of ['pointerup','pointercancel','blur'])window.addEventListener(type,release,type!=='blur');
 });
 popup.addEventListener('keydown',event=>{
  if(event.repeat&&event.target.matches(action)&&['Enter',' '].includes(event.key))event.preventDefault();
 });
 popup.addEventListener('focusin',event=>{
  if(event.target.matches(action+':focus-visible'))
   event.target.append($('entries-heading').querySelector('.items-focus').cloneNode(true));
 });
 for(const type of ['focusout','pointerdown'])popup.addEventListener(type,event=>{
  event.target.closest(action)?.querySelector('.items-focus')?.remove();
 });
}
function itemCheckMark(){
 return '<svg class="item-check" width="20" height="14" viewBox="0 0 20 14" aria-hidden="true">'+
  '<rect x=".5" y=".5" width="13" height="13" rx="1.5"/><path d="M3 7L6 10L11 3" fill="none" stroke-width="1.5"/>'+
  '<rect x="2" y="2" width="16" height="10" fill="none" stroke="currentColor" stroke-dasharray="1 2"/></svg>';
}
function setupSourceAnnotations(path,lines,dialog,view){
 const menu=document.createElement('div');
 menu.className='menu';menu.innerHTML='<button>AI 圈点</button><button>AI 圈点整表</button>';
 const [fallback,whole]=menu.children;dialog.append(menu);
 let armed=null,tables=null;
 function reset(){menu.hidden=true;armed=null;view.style.cursor='';}
 reset();
 dialog.onclose=reset;
 dialog.onpointerdown=e=>{if(!menu.contains(e.target))menu.hidden=true;};
 dialog.addEventListener('keydown',e=>{
  if(e.key==='Escape'&&(armed||!menu.hidden)){e.preventDefault();e.stopImmediatePropagation();reset();}
 },true);
 function selection(){
  const sel=getSelection();
  if(!sel.rangeCount||sel.isCollapsed||!view.contains(sel.anchorNode)||!view.contains(sel.focusNode))return;
  const range=sel.getRangeAt(0),parts=[];
  for(const span of view.querySelectorAll('.source-code')){
   if(!range.intersectsNode(span))continue;
   const part=document.createRange();part.selectNodeContents(span);
   if(span.contains(range.startContainer))part.setStart(range.startContainer,range.startOffset);
   if(span.contains(range.endContainer))part.setEnd(range.endContainer,range.endOffset);
   parts.push(part.toString());
  }
  return parts.join('\n');
 }
 function collect(owner,text){
  menu.hidden=true;
  if(!text?.trim()){armed=owner;view.style.cursor='crosshair';return;}
  if(!openTabs.includes(owner.id))return;
  const entry={id:crypto.randomUUID(),number:owner.next++,title:path+' · 源码批注',question:'',selected:true,state:'待提交',sources:[{path,text}],pdf:[]};
  owner.entries.push(entry);dialog.close();renderEntries();record('add-source-annotation',{number:entry.number});openEditor(entry.id,owner);
 }
 view.onpointerup=e=>{if(armed&&e.button===0&&selection())collect(armed,selection());};
 view.oncontextmenu=e=>{
  if(!/\.(md|markdown)$/i.test(path))return;
  e.preventDefault();reset();
  const line=e.target.closest('.source-line'),index=[...view.children].indexOf(line);
  tables??=window.markdownit().parse(lines.join('\n'),{}).filter(t=>t.type==='table_open');
  const table=tables.find(t=>t.map[0]<=index&&index<t.map[1]);
  const selected=getSelection(),inside=selected.rangeCount&&Array.from(selected.getRangeAt(0).getClientRects()).some(r=>e.clientX>=r.left&&e.clientX<=r.right&&e.clientY>=r.top&&e.clientY<=r.bottom);
  const targets=annotationTargets();
  function choices(text){
   fallback.onclick=()=>collect(targets[0],text);
   renderAnnotationTargets(fallback,targets,owner=>collect(owner,text));
  }
  choices(inside?selection():null);
  whole.hidden=!table;
  whole.onclick=()=>{
   const text=lines.slice(...table.map).join('\n');
   if(targets.length===1)collect(targets[0],text);
   else{whole.hidden=true;choices(text);}
  };
  menu.hidden=false;
  menu.style.left=Math.max(4,Math.min(e.clientX,innerWidth-menu.offsetWidth-6))+'px';
  menu.style.top=Math.max(4,Math.min(e.clientY,innerHeight-menu.offsetHeight-6))+'px';
 };
}
function renderEntries(){
 updateComposerAction();
 const c=current(),references=c.entries.filter(e=>pendingReference(c,e));
 numberPending(c);
 const changed=entriesOwner!==c.id;
 if(changed){entriesOwner=c.id;for(const entry of references)delete entry.contextExpanded;}
 const scroll=changed?0:$('entries').scrollTop;
 $('entries-button').textContent='引用 · '+references.length;
 $('entries-disclosure').hidden=!references.length;
 $('entries-caption').textContent='引用与批注 · '+references.length;
 renderAttachments();
 $('entries').innerHTML=references.map(e=>{
  const id=esc(e.id),protect=running||protectedAnnotation(e);
  const removeLabel=branchOriginEntry(e)?'追问出处暂不可删除':'移除此引用';
  return '<section class="entry" data-entry="'+id+'"><div class="entry-head"><button class="entry-remove" data-remove="'+id+'" aria-label="'+removeLabel+'" title="'+removeLabel+'" '+(protect?'disabled':'')+'>×</button><input type="checkbox" aria-label="选择圈点 '+e.number+'" data-select="'+id+'" '+(e.selected?'checked':'')+(running?' disabled':'')+'>'+itemCheckMark()+'<span class="entry-title" title="'+esc(e.title)+'">#'+e.number+' · '+esc(e.title)+'</span></div>'+
   '<button class="entry-context-preview" data-preview="'+id+'" aria-expanded="'+!!e.contextExpanded+'">'+$('entries-heading').firstElementChild.outerHTML+$('entries-heading').querySelector('.items-focus').outerHTML+'查看上下文</button><div class="entry-context-body" '+(e.contextExpanded?'data-rendered="true">'+referenceContextHtml(e):'hidden>')+'</div>'+
   '<textarea class="entry-question" rows="1" data-inline-reference data-question="'+id+'" aria-label="圈点 '+e.number+' 的单独说明" '+(running?'disabled':'')+'>'+esc(e.question)+'</textarea>'+
   '<div class="entry-images" tabindex="0">'+inlineCommentImages(e)+'</div></section>';
 }).join('');
 mountEditors($('entries'));$('entries').scrollTop=scroll;renderBubbles();
 positionComposerItems();
}

const noteStates=new WeakMap();
function noteState(){
 const c=current();
 if(!noteStates.has(c))noteStates.set(c,{allHidden:false,exceptions:new Set(),full:new Set()});
 return noteStates.get(c);
}
const noteSegments=new Intl.Segmenter(undefined,{granularity:'grapheme'});
function notePreview(text){
 let n=0;
 for(const part of noteSegments.segment(text))if(++n>150)return text.slice(0,part.index)+'…';
 return text;
}
function layoutNotes(){
 for(const answer of document.querySelectorAll('.answer.has-notes')){
  const wide=answer.offsetWidth>=760;
  answer.classList.toggle('side-notes',wide);
  let bottom=-Infinity;
  for(const stack of answer.querySelectorAll('.margin-notes:has(.sticker)')){
   const y=stack.parentElement.getBoundingClientRect().top;
   stack.style.top=wide?Math.max(0,bottom-y)+'px':'';
   bottom=stack.getBoundingClientRect().bottom+7;
  }
  const base=answer.getBoundingClientRect().bottom-parseFloat(getComputedStyle(answer).paddingBottom);
  answer.style.paddingBottom=wide?Math.max(0,Math.ceil(bottom-base))+'px':'';
 }
}
const noteResize=new ResizeObserver(layoutNotes);
function renderBubbles(){
 const state=noteState();
 document.querySelectorAll('.margin-notes').forEach(el=>{el.replaceChildren();el.style.top='';});
 document.querySelectorAll('.answer.has-notes').forEach(el=>{el.classList.remove('has-notes','side-notes');el.style.paddingBottom='';noteResize.unobserve(el);});
 for(const owner of annotationTargets())for(const e of owner.entries){
  if((e.sourceConversationId||owner.id)!==current().id||!e.block||e.state==='已完成'||protectedAnnotation(e))continue;
  let p=$(e.block);if(p?.dataset.joinedInto)p=$(p.dataset.joinedInto);
  const stack=p?.querySelector('.margin-notes');if(!stack)continue;
  const b=document.createElement('button'),text=(e.question||'').trim();
  b.dataset.bubble=e.id;b.dataset.annotationOwner=owner.id;b.title='编辑批注 '+e.number;b.setAttribute('aria-label','编辑批注 '+e.number);
  const toggle=(set)=>{if(!set.delete(e.id))set.add(e.id);renderBubbles();};
  if(!text||state.allHidden!==state.exceptions.has(e.id)){
   b.className='bubble';b.textContent=e.number;
   if(text){b.setAttribute('aria-label','显示批注 '+e.number);b.onclick=event=>{event.stopPropagation();toggle(state.exceptions);};}
   stack.append(b);continue;
  }
  const note=document.createElement('div'),header=document.createElement('div');
  note.className='sticker';header.textContent='批注 '+e.number;
  const preview=notePreview(text),full=state.full.has(e.id);
  const action=(label,set)=>{const button=document.createElement('button');button.textContent=label;button.onclick=event=>{event.stopPropagation();toggle(set);};header.append(button);};
  if(preview!==text)action(full?'缩短':'展开',state.full);
  action('收起',state.exceptions);
  b.className='note-text';b.textContent=full?text:preview;
  note.append(header,b);stack.append(note);
  const answer=p.closest('.answer');if(answer){answer.classList.add('has-notes');noteResize.observe(answer);}
 }
 renderPDFPins();
 refreshSourcePins?.();
 layoutNotes();
}
function documentAnnotationTarget(){
 return (documentTargetID&&openTabs.includes(documentTargetID)&&state.conversations.find(c=>c.id===documentTargetID))||current();
}
function openDocumentAnnotation(id){openEditor(id,documentAnnotationTarget());}
function renderPDFPins(){
 if(!PDF_PIN_PREVIEW)return;
 for(const [index,pdf] of pdfPinDocuments.entries()){
  const preview=$('pdf-pin-preview').children[index],paper=preview.querySelector('.pdf-pin-paper');
  const {page,zoom,revision}=pdf;
  paper.style.width=600*zoom+'px';paper.style.height=800*zoom+'px';
  paper.style.setProperty('--pdf-zoom',zoom);
  preview.querySelector('output').textContent=page+' / 3 · '+Math.round(zoom*100)+'%';
  preview.querySelector('[data-pdf-action="prev"]').disabled=page===1;
  preview.querySelector('[data-pdf-action="next"]').disabled=page===3;
  const markers=paper.querySelector('.pdf-pins');
  markers.replaceChildren();
  for(const entry of documentAnnotationTarget().entries){
   const region=entry.pdf?.[0];
   if(entry.pdfRevision!==revision||region?.page!==page||['已完成','提交中'].includes(entry.state))continue;
   const pin=document.createElement('button');
   pin.type='button';pin.className='bubble';pin.textContent=entry.number;pin.dataset.pdfPin=entry.id;
   pin.setAttribute('aria-label','编辑批注 '+entry.number);
   pin.style.left=(region.x*zoom+4)+'px';pin.style.top=(region.y*zoom)+'px';
   markers.append(pin);
  }
 }
}

if(PDF_PIN_PREVIEW){
 document.body.classList.add('pdf-pin-demo');
 const preview=$('pdf-pin-preview');
 preview.hidden=false;
 for(const pdf of pdfPinDocuments){
  const pane=document.createElement('section');
  pane.setAttribute('aria-label',pdf.name);
  pane.innerHTML='<div class="pdf-pin-title">'+pdf.name+'</div><div class="pdf-pin-viewport">'+
   '<div class="pdf-pin-paper"><article><h2>TeXeed - Theme preview</h2>'+
   '<p>A native workspace for your next paper.</p>'.repeat(24)+'</article><div class="pdf-pins"></div></div></div>'+
   '<div class="pdf-pin-controls"><button type="button" data-pdf-action="prev" aria-label="上一页">‹</button>'+
   '<output></output><button type="button" data-pdf-action="next" aria-label="下一页">›</button>'+
   '<button type="button" data-pdf-action="out" aria-label="缩小">−</button>'+
   '<button type="button" data-pdf-action="in" aria-label="放大">+</button></div>';
  pane.addEventListener('click',event=>{
   const pin=event.target.closest('[data-pdf-pin]');
   if(pin){openDocumentAnnotation(pin.dataset.pdfPin);return;}
   const action=event.target.dataset.pdfAction;
   if(!action)return;
   if(pane.querySelector('[data-pdf-pin="'+CSS.escape(editing||'')+'"]'))commitAnnotation();
   if(action==='prev'||action==='next'){
    pdf.page=Math.min(3,Math.max(1,pdf.page+(action==='next'?1:-1)));
    pane.querySelector('.pdf-pin-viewport').scrollTop=0;
   }else pdf.zoom=Math.min(1.2,Math.max(.35,pdf.zoom*(action==='in'?1.2:1/1.2)));
   renderPDFPins();
  });
  pane.querySelector('.pdf-pin-viewport').addEventListener('scroll',()=>{
   if(pane.querySelector('[data-pdf-pin="'+CSS.escape(editing||'')+'"]'))commitAnnotation();
  });
  preview.append(pane);
 }
}
let composerDraftConversation;
function renderConversation(){
 editorContext.render();
 branchNavigation.refresh();window.refreshBookmarkShelf?.();setAnswerMarking(false);closePopups();status('');
 running=requests.get(state.active)||turnDecision.restore(current())||null;
 const composer=$('composer'), conversation=current();
 if(composerDraftConversation!==undefined&&composerDraftConversation!==conversation.id) loadComposerDraft(composer,conversation.draft);
 else composer.value=conversation.draft;
 composerDraftConversation=conversation.id;
 $('permission').value=current().permission||'完全访问';renderComposerModelChoices();const version=++readingRestoreVersion;restoring=true;renderTurns();setBusy(!!running);restoreComposerHeight();refreshEditors();renderTabs();requestAnimationFrame(()=>restoreReading(current().reading,version));}

function protectedAnnotation(e){return !!(e.sourceLocked||e.isBranchOrigin||e.state==='提交中');}
function removeEntry(id,owner=current()){const e=owner.entries.find(e=>e.id===id);if(!e||protectedAnnotation(e))return;owner.entries=owner.entries.filter(e=>e.id!==id);if(editing===id){editing=null;resetAnnotationDelete();annotationPosition=null;annotationDrag=null;annotationCanDrag=false;$('annotation-editor').hidden=true;}renderEntries();record('remove-entry',{number:e.number});}
function serialize(node){if(node.nodeType===3)return node.nodeValue;if(node.nodeType!==1&&node.nodeType!==11)return '';if(node.nodeType===1){if(node.matches('.margin-notes,.equation-number,.heading-marker,.same-turn-link'))return '';if(node.matches('.math'))return node.dataset.display==='true'?'$$\n'+node.dataset.tex+'$$\n':' $'+node.dataset.tex+'$ ';if(node.matches('img'))return '[图片] '+node.alt;if(node.matches('svg'))return '';}let text=Array.from(node.childNodes).map(serialize).join('');if(node.nodeType===1&&node.matches('p,li,h1,h2,h3,h4,h5,h6,blockquote,.equation,.passage'))text+='\n';return text;}
function wholeReadingFormulaRange(range){
 const formula=node=>(node.nodeType===Node.ELEMENT_NODE?node:node.parentElement)?.closest('.math');
 const from=formula(range.startContainer),to=formula(range.endContainer);
 if(!from&&!to)return range;
 const expanded=range.cloneRange();
 if(from)expanded.setStartBefore(from);
 if(to)expanded.setEndAfter(to);
 return expanded;
}
function serializeReadingClipboard(root, rootBreak = true, quoteSelection = false, compactBlocks = false) {
 let output = '', afterInline = false, afterDisplay = false;
 function appendText(text) {
  text = text.replace(/\r\n?/g, '\n');
  if (afterDisplay && text.startsWith('\n')) text = text.slice(1);
  afterDisplay = false;
  if (afterInline) text = text.replace(/^[ \t]+/, '');
  if (text) { output += text; afterInline = false; }
 }
 function visit(node, addBreak) {
  if (node.nodeType === Node.TEXT_NODE) {
   if (!node.nodeValue.trim() && (node.parentElement?.matches('table,thead,tbody,tfoot,tr,colgroup,blockquote,ul,ol,li') ||
        (quoteSelection||compactBlocks) && node.parentElement?.matches('.passage-body,.passage,[data-reading-columns],.reading-column,.reading-column-extra') ||
        (quoteSelection||compactBlocks) && node.parentNode===root && root.nodeType===Node.DOCUMENT_FRAGMENT_NODE && !(node.previousSibling?.matches?.('strong,em,s')&&/^[ \t]+$/.test(node.data)))) return;
   appendText(node.nodeValue);
   return;
  }
  if (node.nodeType !== Node.ELEMENT_NODE && node.nodeType !== Node.DOCUMENT_FRAGMENT_NODE) return;
  if (node.nodeType === Node.ELEMENT_NODE) {
   if (node.matches('.margin-notes,.equation-number,.heading-marker,.same-turn-link,svg')) return;
   if (node.matches('br[data-reading-line-break]')) { appendText('\n'); return; }
   if (node.matches('li > :is(ul,ol)') && output && !output.endsWith('\n')) {
    output += '\n'; afterInline = false; afterDisplay = false;
   }
   if (node.matches('img')) { appendText('[图片] ' + node.alt); return; }
   if (node.matches('.math[data-tex]')) {
    const tex = node.dataset.tex.replace(/\r\n?/g, '\n').trim();
    const display = node.dataset.display === 'true';
    output = output.replace(/[ \t]+$/, '');
    if (display) {
     if (output && !output.endsWith('\n')) output += '\n';
     output += '$$\n' + tex + '$$\n';
    } else output += ' $' + tex + '$ ';
    afterInline = !display;
    afterDisplay = display;
    return;
   }
  }
  for (const child of node.childNodes) visit(child, true);
  if (addBreak && node.nodeType === Node.ELEMENT_NODE && node.matches('p,li,td,th,h1,h2,h3,h4,h5,h6,blockquote,.equation,.passage') &&
      output && !output.endsWith('\n')) {
   output += '\n';
   afterInline = false;
   afterDisplay = false;
  }
 }
 visit(root, rootBreak);
 return quoteSelection && output.endsWith('\n') ? output.slice(0,-1) : output;
}
function readingClipboardRange(range,fragment=range.cloneContents()){
 const el=node=>node.nodeType===Node.ELEMENT_NODE?node:node.parentElement;
 const firstColumn=el(range.startContainer)?.closest('[data-reading-columns]');
 const lastColumn=el(range.endContainer)?.closest('[data-reading-columns]');
 const shell=el(range.commonAncestorContainer)?.closest('.reading-shell');
 const wide=!!shell&&wideReadingColumns(shell);
 const hasColumns=!!firstColumn||!!lastColumn||!!fragment.querySelector('[data-reading-columns]');
 if(hasColumns&&wide)fragment.querySelectorAll('.reading-column-extra').forEach(node=>node.remove());
 const wholeColumnGroup=wide&&firstColumn&&firstColumn===lastColumn&&
  el(range.startContainer).closest('.reading-column')===firstColumn.querySelector(':scope > .reading-column')&&
  el(range.endContainer).closest('.reading-column')===[...firstColumn.querySelectorAll(':scope > .reading-column')].at(-1)&&
  range.startOffset===0&&range.endContainer.nodeType===Node.TEXT_NODE&&range.endOffset===range.endContainer.length;
 const quoted=node=>(node.nodeType===Node.ELEMENT_NODE?node:node.parentElement)?.closest('blockquote');
 const from=quoted(range.startContainer), to=quoted(range.endContainer);
 const sameQuote=!!(from&&to&&(from.contains(to)||to.contains(from)));
 const rootList=node=>{
  let list=(node.nodeType===Node.ELEMENT_NODE?node:node.parentElement)?.closest('ul,ol');
  while(list?.parentElement.closest('ul,ol'))list=list.parentElement.closest('ul,ol');
  return list;
 };
 const firstList=rootList(range.startContainer),lastList=rootList(range.endContainer);
 const group=node=>(node.nodeType===Node.ELEMENT_NODE?node:node.parentElement)?.closest('[data-reading-list-group]');
 const firstGroup=group(range.startContainer),lastGroup=group(range.endContainer),answer=firstGroup?.closest('.answer');
 const sameGroup=!!(answer&&lastGroup?.closest('.answer')===answer&&firstGroup.dataset.readingListGroup===lastGroup.dataset.readingListGroup);
 const sameList=sameGroup||!!firstList&&firstList===lastList;
 const crossesRule=!!fragment.querySelector('hr');
 const crossesHeading=!!fragment.querySelector('h1,h2,h3,h4,h5,h6');
 const crossesInlineStyle=!!fragment.querySelector('em,strong,s');
 const firstProse=el(range.startContainer)?.closest('.answer .passage-body > :is(p,pre)');
 const lastProse=el(range.endContainer)?.closest('.answer .passage-body > :is(p,pre)');
 const crossesProse=firstProse&&lastProse&&firstProse!==lastProse&&
  firstProse.closest('.answer')===lastProse.closest('.answer')&&!fragment.querySelector('.equation,table,blockquote,ol,ul');
 if(crossesProse&&fragment.querySelector('pre')){
  // Ignore a leading paragraph separator, but retain a break after selected text.
  if(firstProse.matches('pre')&&range.startContainer.nodeType===Node.TEXT_NODE&&
     range.startContainer.data.slice(range.startOffset)==='\n')fragment.querySelector('pre')?.remove();
  const endsAtStart=range.endOffset===0&&range.endContainer===sourceTextNodes(lastProse)[0];
  return serializeReadingClipboard(fragment,true,!endsAtStart,true);
 }
 const lexical=!!fragment.querySelector('[data-reading-lexical]')||
  !!(range.commonAncestorContainer.parentElement?.closest('[data-reading-lexical]'));
 return serializeReadingClipboard(fragment,true,!wholeColumnGroup&&(hasColumns||sameQuote||sameList||crossesRule||(crossesInlineStyle||lexical||crossesProse)&&!crossesHeading),
                                   hasColumns||crossesRule||crossesHeading||crossesInlineStyle||lexical||crossesProse);
}
function showWholeFormulaSelection(target,selectObject=false){
 const selection=window.getSelection();
 if(!selection)return;
 if(selection.rangeCount&&!selection.isCollapsed){
  const selected=selection.getRangeAt(0);
  const expanded=wholeReadingFormulaRange(selected);
  if(expanded!==selected){selection.removeAllRanges();selection.addRange(expanded);}
 }else if(selectObject){
  const formula=target.closest('.answer .math');
  if(formula){const range=document.createRange();range.selectNode(formula);selection.removeAllRanges();selection.addRange(range);}
 }
}
function branchMediaParts(root){
 const parts=[];
 function visit(node,marks=[]){
  if(node.nodeType===Node.TEXT_NODE){
   if(node.nodeValue)parts.push({kind:'text',text:node.nodeValue,...(marks.length?{marks}:{})});
   return;
  }
  if(node.nodeType!==Node.ELEMENT_NODE&&node.nodeType!==Node.DOCUMENT_FRAGMENT_NODE)return;
  if(node.matches?.('.heading-marker,.same-turn-link,.margin-notes,svg'))return;
  if(node.matches?.('.math')){
   parts.push({kind:'formula',tex:node.dataset.tex||'',display:node.dataset.display==='true'});return;
  }
  if(node.matches?.('img')){
   parts.push({kind:'image',alt:node.alt||'',src:node.getAttribute('src')||''});return;
  }
  if(node.matches?.('input,textarea,select')){
   parts.push({kind:'text',text:node.value});return;
  }
  if(node.matches?.('br')){parts.push({kind:'text',text:'\n'});return;}
  if(node.matches?.('strong,em,code,del'))marks=[...marks,node.tagName.toLowerCase()];
  for(const child of node.childNodes)visit(child,marks);
 }
 visit(root);
 return parts;
}
function branchPartQuote(part){
 if(part.kind==='formula')return (part.display?'$$':'$')+part.tex+(part.display?'$$':'$');
 if(part.kind==='image')return ('[图片] '+part.alt).trim();
 return part.text||'';
}
function branchTableSnapshot(table){
 const formattedRows=[...table.rows].map(row=>[...row.cells].map(branchMediaParts));
 const rows=formattedRows.map(row=>row.map(cell=>cell.map(branchPartQuote).join('').trim()));
 return {kind:'table',rows,formattedRows};
}
function targetContext(target,event,selectMedia=true){
 const p=target.closest('.passage'),answer=target.closest('.answer');if(!p||!answer)return null;
 const sel=window.getSelection(),media=target.closest('.math,img,table'),body=p.querySelector('.passage-body');
 let quote='',copyQuote='',selected=false,startBlock=p.id,endBlock,endTextOffset,endMediaIndex,tableEndpoint,endInMedia=false,fragmentParts;
 if(sel?.rangeCount&&!sel.isCollapsed){
  const r=sel.getRangeAt(0),start=r.startContainer.nodeType===1?r.startContainer:r.startContainer.parentElement,end=r.endContainer.nodeType===1?r.endContainer:r.endContainer.parentElement;
  const inside=!event||Array.from(r.getClientRects()).some(rect=>event.clientX>=rect.left&&event.clientX<=rect.right&&event.clientY>=rect.top&&event.clientY<=rect.bottom);
  if(!inside)sel.collapseToStart();
  else if(start.closest('.answer')===answer&&end.closest('.answer')===answer){
   const expanded=wholeReadingFormulaRange(r),fragment=expanded.cloneContents();
   fragmentParts=branchMediaParts(fragment);
   const imageOnly=media?.matches('img')&&fragment.childNodes.length===1&&fragment.firstChild.matches?.('img');
   quote=imageOnly?serialize(fragment).trim():serialize(fragment);copyQuote=readingClipboardRange(expanded,fragment);selected=true;startBlock=start.closest('.passage')?.id||p.id;endInMedia=imageOnly||!!media?.contains(r.endContainer);
   const block=end.closest('.passage'),endBody=block?.querySelector('.passage-body');
   if(endBody?.contains(r.endContainer)){const prefix=document.createRange();prefix.selectNodeContents(endBody);prefix.setEnd(r.endContainer,r.endOffset);const fragment=prefix.cloneContents();fragment.querySelectorAll('.same-turn-link,.heading-marker,.margin-notes,.math,svg').forEach(el=>el.remove());endBlock=block.id;endTextOffset=fragment.textContent.length;
    tableEndpoint=readingTableEndpoint(endBody,r.endContainer,r.endOffset);}
  }
 }
 const unit=media?.matches('table')?media:target.closest('pre,p,li,blockquote,h1,h2,h3,h4,h5,h6,.equation')||body;
 const cell=target.closest('td,th');
 const fenced=unit?.matches('pre')?(unit.querySelector('code')||unit).textContent.replace(/\r?\n$/,''):null;
 let paragraph=fenced??(cell?(cell.querySelector('input,textarea,select')?.value??serializeReadingClipboard(cell,false)):media?.matches('table')?[...media.rows].map(row=>[...row.cells].map(cell=>cell.querySelector('input,textarea,select')?.value??serializeReadingClipboard(cell,false)).join('\t')).join('\n'):serializeReadingClipboard(unit,false));if(!paragraph&&media?.matches('img'))paragraph=media.alt||'图片';
 if(!selected&&media&&selectMedia){
  quote=serialize(media).trim();
  copyQuote=serializeReadingClipboard(media);
 }
 if(!quote.trim())quote=serialize(body).trim();
 const wholeFormula=media?.matches('.math')&&quote.trim()===serialize(media).trim();
 if(media&&body?.contains(media)&&(!selected||endInMedia||wholeFormula)){endBlock=p.id;endMediaIndex=[...body.querySelectorAll('.math,img,table')].indexOf(media);}
 const surrounding=media?.matches('img')?
  [p.previousElementSibling&&serialize(p.previousElementSibling).trim().slice(-32),
   p.nextElementSibling&&serialize(p.nextElementSibling).trim().slice(0,32)].filter(Boolean).join(' … '):undefined;
 const number=media?.matches('.math[data-display="true"]')?media.closest('.equation')?.querySelector(':scope > .equation-number')?.textContent:undefined;
 const preview=media?.matches('.math')?{kind:'formula',tex:media.dataset.tex||'',display:media.dataset.display==='true',...(number?{number}:{})}:media?.matches('img')?{kind:'image',alt:media.alt||'',src:media.getAttribute('src')||'',surrounding}:media?.matches('table')?{kind:'table',rows:[...media.rows].map(row=>[...row.cells].map(cell=>cell.querySelector('input,textarea,select')?.value??cell.textContent))}:null;
 const meaningful=fragmentParts?.filter(part=>part.kind!=='text'||part.text.trim())||[];
 let branchPreview=preview,branchQuote=quote;
 if(!selected&&selectMedia&&media?.matches('table')){
  branchPreview=branchTableSnapshot(media);
  branchQuote=branchPreview.rows.flat().join('\r\n').trim();
 }else if(selected&&meaningful.length&&meaningful.some(part=>part.kind==='formula')){
  const sole=meaningful.length===1?meaningful[0]:null;
  branchPreview=sole?.kind==='formula'?{...sole,...(number?{number}:{})}:{kind:'selection',parts:fragmentParts};
  branchQuote=fragmentParts.map(branchPartQuote).join('').trim();
 }
 const child=target.closest('.passage-body > *'),index=Array.from(body.children).indexOf(child);
 const revisionBlock=index>0?p.id+'-sub'+index:p.id;
 const equationId=media&&(!selected||quote.trim()===serialize(media).trim())?media.closest('.equation')?.id:undefined;
 return {block:startBlock,revisionBlock,equationId,tableObject:!selected&&selectMedia&&media?.matches('table'),quote,copyQuote,selected:selected||!!media&&selectMedia,turn:answer.dataset.turn,endBlock,endTextOffset,endMediaIndex,tableEndpoint,paragraph,preview,branchPreview,branchQuote};
}
function addAnnotation(ctx,c=answerMarkTarget||current()){
 if(!ctx?.selected||!ctx.quote.trim()||!annotationTargets().includes(c))return;
 if(!canReferenceTurn(current().turns.find(turn=>turn.id===ctx.turn)))return;const e={id:crypto.randomUUID(),number:c.next++,sourceConversationId:current().id,title:'AI 回答批注',question:'',selected:true,state:'待提交',sources:[],pdf:[],block:ctx.block,endBlock:ctx.endBlock,endTextOffset:ctx.endTextOffset,endMediaIndex:ctx.endMediaIndex,quote:ctx.quote,preview:['image','formula'].includes(ctx.preview?.kind)?ctx.preview:undefined,citation:window.turnRevision?.citationAt(ctx)};c.entries.push(e);renderEntries();record('add-answer-annotation',{number:e.number,quote:e.quote});openEditor(e.id,c);}
let answerMarking=false;
function setAnswerMarking(active,target=current()){
 answerMarkTarget=active?target:null;
 const was=answerMarking;answerMarking=active;$('thread').classList.toggle('answer-marking',active);
 if(active)status('回答批注模式：选择文字或内容区域；Esc 退出。');
 else if(was&&(!$('status').textContent||$('status').textContent==='回答批注模式：选择文字或内容区域；Esc 退出。')){
  const message='已退出回答批注模式。';status(message);answerMarkingStatusTimer=setTimeout(()=>{answerMarkingStatusTimer=null;if($('status').textContent===message)status('');},3000);
 }
}
function branchPictureHtml(picture) {
 const allowed=/^(?:https?:|data:image\/(?:png|jpeg|gif|webp);|[^a-zA-Z][^:]*|[a-zA-Z0-9_.-]+\/)/i.test(picture.src||'');
 return allowed?'<img class="zoomable-image" tabindex="0" role="button" aria-haspopup="dialog" src="'+esc(picture.src)+'" alt="'+esc(picture.alt)+'">':
  esc(picture.alt||picture.surrounding||'图片（无文字说明）');
}
function branchPartsHtml(parts){
 return parts.map(part=>{
  if(part.kind==='formula')return renderRevisionFormula({tex:part.tex,display:false,raw:'$'+part.tex+'$'});
  if(part.kind==='image')return branchPictureHtml(part);
  return (part.marks||[]).filter(tag=>['strong','em','code','del'].includes(tag)).reduceRight(
   (body,tag)=>'<'+tag+'>'+body+'</'+tag+'>',esc(part.text).replace(/\r\n|\r|\n/g,'<br>'));
 }).join('');
}
function branchTableHtml(preview){
 function cellHtml(cell,rowIndex,column){
  const tag=rowIndex?'td':'th',parts=preview.formattedRows?.[rowIndex]?.[column];
  const text=parts?parts.map(part=>part.kind==='text'?part.text:' ').join('').trim():cell;
  return '<'+tag+' data-literal-width="'+esc(text)+'">'+(parts?branchPartsHtml(parts):esc(cell))+'</'+tag+'>';
 }
 return '<div class="table-wrap draft-origin-table" tabindex="0" aria-label="追问出处表格"><table>'+
  '<colgroup>'+Array.from({length:Math.max(0,...preview.rows.map(row=>row.length))},()=>'<col>').join('')+'</colgroup>'+
  preview.rows.map((row,i)=>'<tr>'+row.map((cell,column)=>cellHtml(cell,i,column)).join('')+'</tr>').join('')+'</table></div>';
}
function fitBranchOriginTable(root){
 const table=root.querySelector('.draft-origin-table table');
 if(!table)return;
 const measure=tableColumnMeasure(table);
 const cols=[...table.querySelectorAll('col')],widths=cols.map(()=>80);
 for(const row of table.rows)for(const [i,cell] of [...row.cells].entries()){
  widths[i]=Math.max(widths[i],Math.min(360,measure.measureText(cell.dataset.literalWidth||'').width+18));
 }
 const total=widths.reduce((a,b)=>a+b,0);
 if(total>0){
  cols.forEach((col,i)=>{col.style.width=(widths[i]*100/total)+'%';});
  table.style.minWidth='max(100%, '+total+'px)';
 }
}
function branchOriginHtml(source){
 const preview=source.preview;let body;
 if(preview?.kind==='formula'&&!current().lastSentAt){
  const tag=/\\tag\*?\{([^{}]+)\}/.exec(preview.tex)?.[1];
  const number=preview.number??(tag?'('+tag+')':'(1)');
  const math=renderRevisionFormula({tex:preview.tex,display:true,raw:'$$'+preview.tex+'$$'});
  body='<div class="equation">'+math+'<span class="equation-number">'+esc(number)+'</span></div>';
 }
 else if(preview?.kind==='formula')body=renderRichText((preview.display?'$$':'$')+preview.tex+(preview.display?'$$':'$'),true);
 else if(preview?.kind==='image')body=branchPictureHtml(preview);
 else if(preview?.kind==='table'&&Array.isArray(preview.rows))body=branchTableHtml(preview);
 else if(preview?.kind==='selection'&&Array.isArray(preview.parts))body=branchPartsHtml(preview.parts);
 else body=renderRichText(source.quote||'');
 return '<section class="branch-origin-view"><header class="branch-origin-header"><button type="button" id="branch-origin-return">返回原文</button><span>追问出处</span></header><div class="rich-text">'+body+'</div></section>';
}
function openBranchFrom(ctx){
 const quote=ctx?.branchQuote||ctx?.quote,preview=ctx?.branchPreview??ctx?.preview;
 if(running||!quote?.trim())return;const parent=current(),index=parent.turns.findIndex(turn=>turn.id===ctx.turn);if(!canReferenceTurn(parent.turns[index]))return;
 const source={parentId:parent.id,turn:ctx.turn,block:ctx.block,endBlock:ctx.endBlock,endTextOffset:ctx.endTextOffset,endMediaIndex:ctx.endMediaIndex,
  ...(ctx.tableEndpoint?{tableEndpoint:ctx.tableEndpoint}:{}),quote,preview};
 const inherited=[...(parent.inheritedContext||[]),...parent.turns.slice(0,index+1).map(turn=>({question:turn.question,answer:window.turnRevision?.snapshot(turn)??turn.answer,annotations:turn.annotations||[],...(turn.decisions?.length?{decisions:turn.decisions}:{})}))];
 const entry={id:crypto.randomUUID(),number:1,title:'追问出处',question:'',selected:true,state:'待提交',sources:[],pdf:[],quote,preview:preview?.kind==='image'?preview:undefined,block:null,sourceLocked:true};
 const title=Array.from(quote.trim()).slice(0,16).join('');
 const child={id:crypto.randomUUID(),title,updatedAt:new Date().toISOString(),turns:[],entries:[entry],next:2,draft:'',permission:parent.permission||'完全访问',model:conversationModel(parent),effort:conversationEffort(parent),branchSource:source,inheritedContext:clone(inherited)};
 state.conversations.push(child);if(!persist()){state.conversations.pop();return;}rememberBranchSelection();openConversation(child.id);document.querySelector('.app').focus({preventScroll:true});record('open-branch',{parent:parent.id,source:ctx.block});
}
const branchSourceSelections=new Map();
function captureTranscriptSelection(){
 const selection=getSelection();
 const endpoint=(node,offset)=>{
  const body=(node?.nodeType===3?node.parentElement:node)?.closest?.('.passage-body');
  if(!body||!$('thread').contains(body))return null;
  const prefix=document.createRange();prefix.selectNodeContents(body);prefix.setEnd(node,offset);
  const parts=prefix.cloneContents();parts.querySelectorAll('.same-turn-link,.heading-marker,.margin-notes,.math,svg').forEach(el=>el.remove());
  return [body.closest('.passage').id,parts.textContent.length];
 };
 if(selection.rangeCount&&!selection.isCollapsed){
  const range=selection.getRangeAt(0);
  const atom=range.startContainer===range.endContainer&&range.endOffset===range.startOffset+1
   ?range.startContainer.childNodes[range.startOffset]:null;
  const body=atom?.matches?.('.answer .equation > .math')?atom.closest('.passage-body'):null;
  if(body){
   const formula={block:body.closest('.passage').id,tex:atom.dataset.tex,index:Array.from(body.querySelectorAll('.math')).indexOf(atom)};
   return {formula};
  }
 }
 return {from:endpoint(selection.anchorNode,selection.anchorOffset),to:endpoint(selection.focusNode,selection.focusOffset)};
}
function restoreTranscriptSelection(saved){
 if(saved.formula){
  const {block,tex,index}=saved.formula,atom=$(block)?.querySelectorAll('.passage-body .math')[index];
  if(atom?.matches('.equation > .math')&&atom.dataset.tex===tex){
   const range=document.createRange(),selection=getSelection();
   range.selectNode(atom);selection.removeAllRanges();selection.addRange(range);
  }
  return;
 }
 const endpoint=spec=>{
  if(!spec)return null;
  const [block,at]=spec,body=$(block)?.querySelector('.passage-body');if(!body)return null;
  let rest=at;for(const node of sourceTextNodes(body)){if(rest<=node.length)return [node,rest];rest-=node.length;}
  return null;
 };
 const a=endpoint(saved.from),b=endpoint(saved.to);if(a&&b)getSelection().setBaseAndExtent(...a,...b);
}
function rememberBranchSelection(){
 const input=$('composer');
 branchSourceSelections.set(current().id,{input:[input.selectionStart,input.selectionEnd,input.selectionDirection],
  reading:captureTranscriptSelection()});
}
function restoreBranchSelection(){
 const saved=branchSourceSelections.get(current().id);if(!saved)return;
 $('composer').setSelectionRange(...saved.input);
 restoreTranscriptSelection(saved.reading);
}
function returnBranchOrigin(){
 const child=current(),source=child.branchSource,parent=source&&state.conversations.find(c=>c.id===source.parentId),turn=parent?.turns.find(t=>t.id===source.turn);if(!parent||!turn){status('原会话或来源已不存在。');return;}
 revealFoldedTurn(turn,parent.turns);openConversation(parent.id);cancelReadingRestore();const marker=()=>document.querySelector('[data-revision-ref="'+CSS.escape('branch:'+child.id)+'"]'),owner=()=>marker()?.closest('.passage')||$(source.block);
 if(revealHeadingAncestors(turn,marker()||branchQuoteRange(source)?.startContainer||owner())){persist(current());renderTurns();}
 let pendingCenter=false;
 if(!revealRevisedTableEndpoint(turn,source,marker()?.closest('.passage')||$(source.endBlock)||owner())){
  const media=branchSourceMedia(source,owner()?.querySelector('.passage-body'));
  const center=box=>{
   if(!box)return;
   const viewport=$('reader'),clip=viewport.getBoundingClientRect();
   lastReaderBounds=clip;readerRounding=0;chromeScrollOffset=null;
   viewport.scrollTop+=box.top-clip.top-clip.height/2;
  };
  if(media?.matches('.equation > .math')){
   // The scrollbar observer lays out the horizontal rail before the first frame.
   pendingCenter=true;
   queueReadingNavigation(()=>{
    center((marker()||media.parentElement)?.getBoundingClientRect());
    saveReading();
   });
  }else{
   const quote=source.preview?.kind==='formula'&&media?null:branchQuoteRange(source);
   const quoteRect=quote?.getClientRects()[0];
   const table=quote?.startContainer.parentElement?.closest('.table-wrap');
   if(table&&quoteRect){
    const left=table.getBoundingClientRect().left+table.clientLeft;
    if(quoteRect.left<left||quoteRect.left>left+table.clientWidth)table.scrollLeft+=quoteRect.left-left-20;
   }
   center(quoteRect||(media||marker()||owner())?.getBoundingClientRect());
  }
 }
 if(!pendingCenter)saveReading();
 document.querySelector('.app').focus({preventScroll:true});restoreBranchSelection();
}
function branchQuoteRange(source){
 const body=$(source.block)?.querySelector('.passage-body'),quote=String(source.quote||'').trim();
 if(!body||!quote||source.endBlock&&source.endBlock!==source.block)return null;
 const text=sourceText(body),start=text.indexOf(quote);
 if(start<0||text.indexOf(quote,start+1)>=0)return null;
 const range=document.createRange(),end=start+quote.length;
 let offset=0,started=false;
 for(const node of sourceTextNodes(body)){
  const next=offset+node.length;
  if(!started&&start<next){range.setStart(node,start-offset);started=true;}
  if(started&&end<=next){range.setEnd(node,end-offset);return range;}
  offset=next;
 }
 return null;
}
function expandSections(turn,parents){
 let changed=false;
 for(const item of parents)if(turn.sections?.[item.id]){turn.sections[item.id]=false;changed=true;}
 return changed;
}
function revealHeadingAncestors(turn,target){
 const node=target?.nodeType===Node.TEXT_NODE?target.parentElement:target;
 const passage=node?.closest('.passage'),answer=passage?.closest('.answer');
 if(!answer||!turn.sections)return false;
 const ancestors=[];
 const blocks=[];
 for(const item of answer.querySelectorAll(':scope>.passage')){
  const columns=item.querySelector(':scope > .passage-body > [data-reading-columns]');
  if(!columns)blocks.push({block:item,heading:item.querySelector('h1,h2,h3,h4,h5,h6')});
  else if(wideReadingColumns(item)||node===item)blocks.push({block:item});
  else for(const block of columnBodyBlocks(columns))blocks.push({
   block,heading:block.matches('h1,h2,h3,h4,h5,h6')?block:null
  });
 }
 for(const {block,heading} of blocks){
  const reached=block===node||block.contains(node);
  if(heading){
   const level=Number(heading.tagName.slice(1));
   while(ancestors.length&&ancestors.at(-1).level>=level)ancestors.pop();
   if(!reached)ancestors.push({level,id:block.id});
  }
  if(reached){
   return expandSections(turn,ancestors);
  }
 }
 return false;
}
let annotationPosition=null,annotationDrag=null,annotationCanDrag=false,annotationDeleteArmed=false;
let annotationReadingOffset=null,annotationReadingSize=null,annotationViewportRefit=null;
function recordAnnotationReadingGeometry(){
 const reader=$('reader');
 annotationReadingOffset=reader.scrollTop;
 annotationReadingSize=[reader.clientWidth,reader.clientHeight];
}
function annotationViewportResized(){
 const reader=$('reader');
 return annotationCanDrag&&annotationReadingSize&&
  (annotationReadingSize[0]!==reader.clientWidth||annotationReadingSize[1]!==reader.clientHeight);
}
function refitAnnotationViewport(){
 if(!annotationCanDrag||!editing)return;
 const token={id:editing};annotationViewportRefit=token;
 requestAnimationFrame(()=>requestAnimationFrame(()=>{
  if(annotationViewportRefit!==token||editing!==token.id)return;
  recordAnnotationReadingGeometry();annotationViewportRefit=null;
 }));
}
function resetAnnotationDelete(){annotationDeleteArmed=false;$('annotation-delete-hint').hidden=true;}
function positionAnnotationDeleteHint(){
 if(!annotationCanDrag||!annotationDeleteArmed)return;
 const rect=$('delete-annotation').getBoundingClientRect(),hint=$('annotation-delete-hint');
 hint.style.left=rect.left+'px';hint.style.top=(rect.top-25)+'px';
}
function sizeAnswerAnnotation(){
 const input=$('annotation-input'),frame=input.closest('.code-editor');
 const entry=annotationOwner?.entries.find(e=>e.id===editing);
 const host=annotationCanDrag&&entry&&$(entry.block)?.closest('.answer');
 if(host&&host.classList.contains('side-notes')&&host.offsetWidth<760)layoutNotes();
 $('annotation-editor').style.width=host?Math.max(220,Math.min(340,host.getBoundingClientRect().width-24))+'px':'';
 if(!frame)return;
 const prior=input.scrollTop;
 input.style.height='0px';
 const height=Math.min(200,Math.max(72,input.scrollHeight));
 input.style.height=height+'px';frame.style.height=(height+3)+'px';
 input.scrollTop=prior;
}
function updateAnnotationDeleteHint(){const e=annotationOwner?.entries.find(entry=>entry.id===editing),button=$('delete-annotation');if(!e)return;button.disabled=protectedAnnotation(e);button.title=button.disabled?'受保护的来源不能删除':annotationCanDrag?'点击两次删除此条批注':'双击删除此条批注';button.setAttribute('aria-label',button.title);}
function openEditor(id,owner=current()){
 const e=owner.entries.find(e=>e.id===id);if(!e)return;
 commitAnnotation();annotationOwner=owner;deleteKeyboardAt=0;editing=id;annotationPosition=null;
 if((e.sources?.length||e.pdf?.length)&&!e.block&&owner!==documentAnnotationTarget()&&openTabs.includes(owner.id)){
  state.documentTargetID=documentTargetID=owner.id;persist();renderPDFPins();refreshSourcePins?.();
 }
 annotationCanDrag=!!(e.block&&$(e.block)?.closest('.answer'));
 const popup=$('annotation-editor'),input=$('annotation-input');
 popup.querySelector('.annotation-header').dataset.draggable=String(annotationCanDrag);
 popup.classList.toggle('answer-annotation',annotationCanDrag);
 popup.classList.toggle('source-annotation',!annotationCanDrag&&!!e.sources?.length);
 $('annotation-image-status').hidden=false;
 $('annotation-title').innerHTML=esc('#'+e.number+' · '+e.title)+'<span class="anchor-state"></span>';
 input.value=e.question;popup.hidden=false;resetAnnotationDelete();updateAnnotationDeleteHint();refreshEditors();sizeAnswerAnnotation();positionEditor();
 input.focus({preventScroll:true});
 input.setSelectionRange(input.value.length,input.value.length);
 annotationViewportRefit=null;
 recordAnnotationReadingGeometry();
}
function commitAnnotation(){if(!editing)return;const e=annotationOwner?.entries.find(e=>e.id===editing);if(e)e.question=$('annotation-input').value;record('commit-annotation',{id:editing});editing=null;resetAnnotationDelete();annotationPosition=null;annotationDrag=null;annotationCanDrag=false;$('annotation-editor').hidden=true;}
function confirmAnnotation(id){
 const e=(editing===id?annotationOwner:current()).entries.find(e=>e.id===id);if(!e)return;
 const fromPopup=editing===id;
 const focus=fromPopup&&$('annotation-editor').contains(document.activeElement)?document.activeElement:null;
 if(fromPopup)commitAnnotation();
 if(focus&&focus===document.activeElement)focus.blur();
 e.selected=true;renderEntries();
 closeComposerItems('entries-dialog');
 record('confirm-annotation',{id});
}
function positionEditor(){
 if(!editing)return;
 const e=annotationOwner?.entries.find(e=>e.id===editing),box=$('annotation-editor');
 if(!e)return;
 const pinID=CSS.escape(editing);
 const documentPin=document.querySelector('[data-pdf-pin="'+pinID+'"],[data-source-pin="'+pinID+'"]');
 const answerPin=annotationCanDrag&&document.querySelector('[data-bubble="'+pinID+'"]');
 const anchor=documentPin||(answerPin&&answerPin.classList.contains('note-text')?readingAnchor(e.block):answerPin)||readingAnchor(e.block),viewport=(documentPin?.closest('.pdf-pin-viewport,.source-pin-viewport')||$('reader')).getBoundingClientRect();
 const r=anchor?.getBoundingClientRect();
 box.hidden=false;
 const label=$('annotation-title').querySelector('.anchor-state');
 if(label)label.textContent=r&&anchor.getClientRects().length&&r.bottom>=viewport.top&&r.top<=viewport.bottom?'':'原位置在视野外';
 if(annotationCanDrag){
  const x=annotationPosition?.x??(answerPin&&anchor===answerPin?r.left:viewport.right-30),y=annotationPosition?.y??((answerPin&&anchor===answerPin?r.bottom:r?.top+24||viewport.top)+4);
  box.style.left=Math.max(8,Math.min(x,innerWidth-box.offsetWidth-8))+'px';
  box.style.top=Math.max(8,Math.min(y,innerHeight-box.offsetHeight-8))+'px';
  positionAnnotationDeleteHint();
 }else if(annotationPosition){
  annotationPosition.x=Math.max(0,Math.min(annotationPosition.x,innerWidth-box.offsetWidth));
  annotationPosition.y=Math.max(0,Math.min(annotationPosition.y,innerHeight-box.offsetHeight));
  box.style.left=annotationPosition.x+'px';box.style.top=annotationPosition.y+'px';
 }else{
  box.style.left=Math.max(12,Math.min((r?.right||viewport.right)-28,innerWidth-box.offsetWidth-12))+'px';
  const limit=documentPin?innerHeight:viewport.bottom;
  box.style.top=Math.max(viewport.top,Math.min(r?.top+28||viewport.top,limit-box.offsetHeight-8))+'px';
 }
}
const annotationHeader=$('annotation-editor').querySelector('.annotation-header');
annotationHeader.addEventListener('pointerdown',event=>{if(!annotationCanDrag||event.button!==0||event.target.closest('button'))return;const rect=$('annotation-editor').getBoundingClientRect();annotationDrag={pointer:event.pointerId,x:event.clientX,y:event.clientY,left:rect.left,top:rect.top};annotationHeader.setPointerCapture(event.pointerId);event.preventDefault();});
annotationHeader.addEventListener('pointermove',event=>{if(!annotationDrag||annotationDrag.pointer!==event.pointerId)return;annotationPosition={x:annotationDrag.left+event.clientX-annotationDrag.x,y:annotationDrag.top+event.clientY-annotationDrag.y};positionEditor();});
annotationHeader.addEventListener('pointerup',event=>{if(annotationDrag?.pointer===event.pointerId){annotationDrag=null;annotationHeader.releasePointerCapture(event.pointerId);}});
annotationHeader.addEventListener('pointercancel',()=>{annotationDrag=null;});
$('annotation-editor').addEventListener('pointerleave',resetAnnotationDelete);
$('annotation-editor').addEventListener('focusout',()=>queueMicrotask(()=>{if(!$('annotation-editor').contains(document.activeElement))resetAnnotationDelete();}));
$('annotation-editor').addEventListener('keydown',event=>{
 if(event.key==='Escape'&&!event.isComposing){event.preventDefault();event.stopPropagation();}
 if(event.key!=='Tab'||event.isComposing||event.metaKey||event.altKey)return;
 const controls=[$('annotation-input'),$('delete-annotation'),$('send-annotation')].filter(control=>!control.disabled);
 const i=controls.indexOf(event.target);
 if(i<0||(!event.ctrlKey&&i===0))return;
 event.preventDefault();event.stopPropagation();
 controls[(i+controls.length+(event.shiftKey?-1:1))%controls.length].focus({preventScroll:true});
});

function hideReadingMenus(restore=true){
 const menu=document.querySelector('.reading-command-menu:not([hidden])');
 if(!menu)return false;
 const focus=menu.contains(document.activeElement);
 menu.hidden=true;
 if(restore&&focus)(menu.returnFocus?.isConnected?menu.returnFocus:$('reader')).focus({preventScroll:true});
 return true;
}
function closePopups(closeEditor=false,keepReadingMenu=false){
 if(!keepReadingMenu)hideReadingMenus();
 composerOptions?.close(false);closeComposerItems();composerChoices?.close();
 if(closeEditor)commitAnnotation();
}
function placePopup(id,anchor,above=false){const el=$(id);el.hidden=false;const r=anchor.getBoundingClientRect();el.style.left=Math.max(6,Math.min(r.left,innerWidth-el.offsetWidth-8))+'px';el.style.top=Math.max(6,Math.min(above?r.top-el.offsetHeight:r.bottom+4,innerHeight-el.offsetHeight-8))+'px';}
function renderComposerFollowUps(){
 const conversation=current(),pending=conversation.prototypeFollowUps||[];
 const paused=conversation.prototypeQueuePaused??(!running&&pending.length>0);
 const list=$('composer-queue-items'),resume=$('resume-composer-queue');
 $('composer-follow-ups').hidden=!pending.length;
 $('composer-queue-heading').textContent=paused?'待处理消息 · 已暂停':'待处理消息';
 resume.hidden=!paused||!pending.some(item=>!item.state||item.state==='pending');
 const retained=new Map([...list.children].map(row=>[row.dataset.id,row]));
 const rows=pending.map(entry=>{
  let row=retained.get(entry.id);
  if(row?.dataset.editing==='true'&&row.dataset.conversation===conversation.id&&
     (entry.state||'pending')==='pending')return row;
  const phase=entry.state==='dispatching'&&!running?'unknown':entry.state||'pending',kind=entry.kind||'queue',canSteer=!!running&&kind==='queue'&&phase==='pending';
  const count=entry.entryCount??((entry.annotations?.length||0)+(entry.prototypeAttachments?.length?1:0));
  const stamp=JSON.stringify([entry.prompt,phase,kind,canSteer,count,entry.error]);
  if(row?.dataset.stamp===stamp)return row;
  row=document.createElement('li');row.className='composer-queue-row';row.dataset.id=entry.id;row.dataset.stamp=stamp;row.dataset.conversation=conversation.id;
  const add=(action,text,label,fire,enabled=true)=>{
   const button=document.createElement('button');button.type='button';button.dataset.action=action;button.textContent=text;
   button.title=label;button.setAttribute('aria-label',label);button.disabled=!enabled;button.onclick=fire;row.append(button);
  };
  const change=(update)=>mutateComposerQueue(conversation,update);
  const swap=offset=>change(items=>{
   const from=items.findIndex(item=>item.id===entry.id),to=from+offset;
   if(from<0||to<0||to>=items.length)return null;
   [items[from],items[to]]=[items[to],items[from]];return items;
  });
  add('remove','×','删除这条待处理消息',()=>change(items=>items.filter(item=>item.id!==entry.id)),phase!=='dispatching'&&(kind!=='steer'||phase!=='pending'));
  if(phase==='failed'||phase==='unknown')add('retry','重试',kind==='steer'?'将此消息作为下一轮排队发送':'确认后再次发送',()=>change(items=>items.map(item=>item.id===entry.id?{...item,kind:'queue',state:'pending'}:item)));
  if(kind==='queue'&&phase==='pending'){
   if(canSteer)add('convert','转为引导','将排队消息交给当前任务',()=>convertComposerFollowUp(conversation,entry));
   add('down','↓','下移',()=>swap(1));add('up','↑','上移',()=>swap(-1));
   add('edit','编辑','编辑消息文字',()=>{
    const editor=document.createElement('div');editor.className='composer-queue-edit';
    const input=document.createElement('textarea');input.rows=1;input.value=entry.prompt;input.setAttribute('aria-label','编辑排队消息');
    input.onkeydown=event=>{
     if(event.isComposing||event.shiftKey||event.altKey||event.metaKey)return;
     if(event.ctrlKey&&event.key.toLowerCase()==='a'){
      event.preventDefault();event.stopPropagation();input.select();return;
     }
     if((event.ctrlKey&&event.key==='Enter')||(!event.ctrlKey&&event.key==='Escape')){
      event.preventDefault();event.stopPropagation();
     }
    };
    const save=document.createElement('button');save.type='button';save.textContent='保存';save.setAttribute('aria-label','保存消息文字');
    save.onclick=()=>{
     if(!count&&!input.value.trim())return;
     row.dataset.editing='false';delete row.dataset.stamp;
     if(!change(items=>items.map(item=>item.id===entry.id?{...item,prompt:input.value}:item)))row.dataset.editing='true';
    };
    editor.append(input,save);row.replaceChildren(editor);row.dataset.editing='true';input.focus();input.setSelectionRange(0,0);
   });
  }
  const name=document.createElement('span');name.className='composer-queue-label';name.title=entry.error??entry.prompt;
  name.textContent=(kind==='steer'?'引导':'排队')+' · '+(phase==='unknown'?'结果未知':phase==='failed'?'失败':kind==='steer'&&phase==='dispatching'?'发送中':'等待')+'  '+(entry.prompt||'引用与附件')+(count?'  [引用/附件 '+count+']':'');
  if(!count&&(entry.prompt?.endsWith('\n')||entry.prompt?.endsWith('\r')))name.classList.add('ends-break');
  row.append(name);return row;
 });
 for(let index=0;index<rows.length;index++)if(list.children[index]!==rows[index])list.insertBefore(rows[index],list.children[index]??null);
 for(const row of [...list.children])if(!rows.includes(row))row.remove();
}
function mutateComposerQueue(conversation,update){
 const before=conversation.prototypeFollowUps,after=update([...(before||[])]);
 if(!after)return false;
 conversation.prototypeFollowUps=after;
 if(!persist()){conversation.prototypeFollowUps=before;return false;}
 const focused=$('composer-queue-items').contains(document.activeElement);
 renderComposerFollowUps();
 if(focused)document.querySelector('main.app').focus({preventScroll:true});
 return true;
}
function convertComposerFollowUp(conversation,entry){
 if(!running||conversation!==current())return;
 const turns=running.turn.segments;
 turns.push({kind:'activity',text:'已引导当前任务：'+entry.prompt,time:new Date().toISOString()});
 if(!mutateComposerQueue(conversation,items=>items.map(item=>item.id===entry.id?stageComposerSteering(item,running.turn):item))){turns.pop();return;}
 renderTurns();
 status('排队消息已转为引导，等待当前任务交接。');
}
function stageComposerSteering(entry,turn){
 return {...entry,kind:'steer',state:'dispatching',target:turn.id};
}
function finishComposerSteers(conversation,turn,succeeded){
 const pending=conversation?.prototypeFollowUps;
 if(!pending)return;
 const applies=item=>item.kind==='steer'&&item.state==='dispatching'&&item.target===turn.id;
 conversation.prototypeFollowUps=succeeded?pending.filter(item=>!applies(item)):
  pending.map(item=>applies(item)?{...item,state:'unknown'}:item);
 if(!succeeded&&conversation.prototypeFollowUps.length)conversation.prototypeQueuePaused=true;
}
function composerWaitingTurn(){
 const c=current();
 if(running||!c||$('composer').value.trim()||c.entries.some(e=>e.selected&&pendingReference(c,e)&&hasAnnotationContent(e)))return;
 return c.turns.findLast(t=>t.decision&&!t.decision.confirmed);
}
function updateComposerAction(){
 const waiting=composerWaitingTurn(),stop=$('stop');
 $('send').hidden=!!running||!!waiting;
 stop.hidden=!$('send').hidden;
 const label=waiting?'停止等待并结束本轮':'停止回答';
 if(stop.title!==label){stop.title=label;stop.setAttribute('aria-label',label);}
}
function setBusy(value){
 $('composer-steer').disabled=!value;$('composer-enqueue').disabled=!value;
 if(value)composerChoices?.close();
 for(const id of ['permission','model','effort'])$(id).disabled=value;
 renderEntries();renderComposerFollowUps();
}
function hasAnnotationContent(e){return !!(e.question?.trim()||contextText(e).trim()||e.pdf?.length||e.isPoint);}
function submitComposerFollowUp(mode){
 if(!running)return;
 const c=current(),draft=$('composer').value,prompt=draft.trim();
 if(editing)commitAnnotation();
 const entries=c.entries,files=c.prototypeAttachments;
 const selected=entries.filter(e=>e.selected&&pendingReference(c,e));
 if(!prompt&&!selected.some(hasAnnotationContent)){status('请输入消息，或选择要发送的标注。');return;}
 const previous=c.prototypeFollowUps,previousPaused=c.prototypeQueuePaused,entry={id:crypto.randomUUID(),prompt,activeSource:editorContext.selected()};
 entry.annotations=clone(selected);
 entry.prototypeAttachments=clone((files||[]).filter(file=>file.selected!==false));
 c.entries=entries.filter(e=>branchOriginEntry(e)||!selected.includes(e));
 c.prototypeAttachments=(files||[]).filter(file=>file.selected===false);
 const records=running.turn.segments;
 if(mode==='queue'){c.prototypeFollowUps=[...(previous||[]),entry];c.prototypeQueuePaused??=false;}
 else {c.prototypeFollowUps=[...(previous||[]),stageComposerSteering(entry,running.turn)];records.push({kind:'activity',text:'已引导当前任务：'+prompt,time:new Date().toISOString()});}
 c.draft='';
 if(!persist()){
  c.draft=draft;c.entries=entries;c.prototypeAttachments=files;c.prototypeFollowUps=previous;c.prototypeQueuePaused=previousPaused;
  if(mode!=='queue')records.pop();
  return;
 }
 loadComposerDraft($('composer'),'');refreshEditors();renderEntries();renderComposerFollowUps();
 if(mode==='steer')renderTurns();
 status(mode==='queue'?'消息已排队。':'引导已保存，等待当前任务交接。');
}
function dispatchComposerQueue(){
 const c=current(),next=c.prototypeFollowUps?.find(item=>(!item.state||item.state==='pending')&&(!item.kind||item.kind==='queue'));
 if(next&&!running&&!c.prototypeQueuePaused)send(null,next);
}
function resumeComposerQueue(){
 const c=current(),before=c.prototypeQueuePaused;c.prototypeQueuePaused=false;
 if(!persist()){c.prototypeQueuePaused=before;return;}
 renderComposerFollowUps();dispatchComposerQueue();
}
const playbackResponseMs=1700;
function scrollAnswerStart(t){
 const locate=()=>{
  const area=$('reader'),rule=$(t.id)?.querySelector('.answer-start-divider');
  if(rule?.getClientRects().length)area.scrollTop+=rule.getBoundingClientRect().top-area.getBoundingClientRect().top-13;
 };
 queueReadingNavigation(locate);
 locate();
}
const prototypeCommandGrants=new Set();
function profileForPlayback(turn) {
 const profile = connections.active();
 if (!profile) {status('请在 AI 设置中激活已配置的连接。');return null;}
 if (turn?.request?.connectionProfileId && turn.request.connectionProfileId !== profile.id) {
  status('请在 AI 设置中重新激活本轮原先的连接后继续。');return null;
 }
 return profile;
}
const editorContext=setupActiveSource(current,[...Object.keys(DATA.sourceFiles||{}),...Object.keys(DATA.sourceDrafts||{})]);
const agyRevisionUnsupported='Antigravity CLI (agy) 暂不支持 AI 写回改稿。请切换连接后继续。';
function send(retryTurn=null,queued=null){
 if(running)return;
 const c=current();
 const prompt=retryTurn?(retryTurn.prompt??retryTurn.question):queued?.prompt??$('composer').value.trim();
 const selected=retryTurn?clone(retryTurn.request?.annotations||retryTurn.annotations||[]):queued?clone(queued.annotations||[]):c.entries.filter(e=>e.selected&&pendingReference(c,e));
 const attachments=retryTurn?clone(retryTurn.request?.prototypeAttachments||[]):queued?clone(queued.prototypeAttachments||[]):clone((c.prototypeAttachments||[]).filter(file=>file.selected!==false));
 if(editing)commitAnnotation();
 if(!prompt&&!selected.some(hasAnnotationContent)){status('请输入问题，或选择要发送的标注。');return;}
 const profile=profileForPlayback(retryTurn);
 if(!profile)return;
 const model=profile.type==='agy'&&retryTurn?.request?.model||conversationModel(c);
 if (!prototypeModels(profile.type).some(([id])=>id===model)) {status('当前会话选择的模型暂不可用，请刷新模型或选择其他模型。');return;}
 const effort=(profile.type==='agy'?retryTurn?.request?.effort:null) ?? conversationEffort(c);
 if (!prototypeComposerModels.effortOptions(model).some(([value])=>value===effort)) {status('当前会话的推理强度暂不可用，请重新选择。');return;}
 if(selected.length>20){status('每批最多 20 个问题，请分批提交。');return;}
 const notes=retryTurn?[]:annotationRevisionRequests(prompt,selected,c.turns);
 const explicit=!retryTurn&&prototypeRevisionRequest(prompt,c.turns);
 if(new Set(notes.map(note=>note.target)).size>1||(notes.length&&explicit&&explicit.target!==notes[0].target)){
  status('本次有多个改稿目标，请分别发送对应的批注。');return;
 }
 const revision=notes[0]||explicit;
 if(profile.type==='agy'){
  if(attachments.length){status('Antigravity CLI (agy) 暂不支持附件。');return;}
  if(revision){status(agyRevisionUnsupported);return;}
  if(selected.some(entry=>entry.preview?.kind==='image'||entry.citation?.kind==='image'||entry.pdf?.some(region=>region.image))){
   status('Antigravity CLI (agy) 暂不支持图片或截图。请取消勾选这类引文或切换连接。');return;
  }
 }
 const outgoing=clone(selected).map((e,i)=>({...e,number:i+1}));
 closePopups(true);const beforeSend={entries:c.entries,draft:c.draft,title:c.title,updatedAt:c.updatedAt,lastSentAt:c.lastSentAt,
  prototypeAttachments:c.prototypeAttachments,prototypeFollowUps:c.prototypeFollowUps};c.updatedAt=new Date().toISOString();const question=[prompt,...outgoing.map(e=>'#'+e.number+' · '+e.title+'：'+(e.question?.trim()||summarizeSnapshot(e)))].filter(Boolean).join('\n');
 const annotations=outgoing.map(e=>({...e,summary:summarizeSnapshot(e),block:null}));
 const t={id:'sim-'+crypto.randomUUID(),question,prompt,annotations,request:{prompt,activeSource:retryTurn?(retryTurn.request?.activeSource??null):queued?(queued.activeSource??null):editorContext.selected(),annotations:clone(outgoing),...(attachments.length?{prototypeAttachments:attachments}:{}),connectionProfileId:profile.id,model,effort,displayInstructions:DATA.prompts.answer,titleInstructions:DATA.prompts.title,...(c.inheritedContext?{inheritedContext:clone(c.inheritedContext)}:{})},answer:'',answerHtml:'',incomplete:true,sentAt:new Date().toISOString(),segments:[]};
 if(revision){
  Object.assign(t,{id:crypto.randomUUID(),incomplete:false,answeredAt:t.sentAt});
  c.turns.push(t);if(!queued){c.draft='';c.entries=c.entries.filter(e=>branchOriginEntry(e)||!selected.includes(e));c.prototypeAttachments=(c.prototypeAttachments||[]).filter(file=>file.selected===false);}
  else c.prototypeFollowUps=c.prototypeFollowUps.filter(item=>item.id!==queued.id);
  c.lastSentAt=t.sentAt;
  if(!persist()){c.turns.pop();Object.assign(c,beforeSend);return;}
  if(!queued){loadComposerDraft($('composer'),'');refreshEditors();}renderTurns();renderEntries();renderComposerFollowUps();
  window.turnRevision.askAi(revision.target,revision.instruction,{replyId:t.id,entryId:revision.entry?.id,remaining:notes.slice(1).map(note=>note.entry.id)});return;
 }
 c.lastSentAt=t.sentAt;c.turns.push(t);
 if(queued)c.prototypeFollowUps=c.prototypeFollowUps.filter(item=>item.id!==queued.id);
 else if(!retryTurn){c.entries=c.entries.filter(e=>branchOriginEntry(e)||!selected.includes(e));c.draft='';c.prototypeAttachments=(c.prototypeAttachments||[]).filter(file=>file.selected===false);}
 if(c.title==='新对话')c.title=shortTitle(question);
 if(!persist()){c.turns.pop();Object.assign(c,beforeSend);return;}
 if(!retryTurn&&!queued){loadComposerDraft($('composer'),'');refreshEditors();}selected.forEach(e=>e.state='提交中');
 const job={turn:t,selected,timers:[],history:profile.type==='agy'?undefined:turnDecision.requestHistory(c,c.turns.length-1)};
 requests.set(c.id,job);running=job;renderTabs();status('');setBusy(true);renderTurns();scrollEnd();record('send',{question,entries:selected.map(e=>e.number)});
 const mode=$('playback-mode').value;
 const finish=decision=>{
  if(requests.get(c.id)!==job)return;
  if(mode==='project-decision'&&decision===undefined){
   const options=[['逐步推导','保留推导中的关键等式。','采用推导路线：由四条边长度均为 a，得周长为 a + a + a + a。'],
    ['先看例子','用一个数值例子开头。','采用例子路线：边长为 3 时，周长为 12。']];
   setPendingStatus(job,'等待你的决定…');
   job.dismissDecision=window.turnRevision.showDecision({title:'需要你的决定',
    message:['你想先看哪一种说明？',...options.map(([label,note])=>label+'：'+note)].join('\n\n'),
    choices:options.map(([label,,answer])=>[label,()=>finish({answer})]),
    deny:()=>finish({answer:'没有收到决定；先保留两条路线，不代你选择。'}),
    revise:feedback=>finish({answer:'按你的意见继续：'+feedback})});
   return;
  }
  if(mode==='command-approval'&&decision===undefined){
   if(c.permission==='只读'){finish({answer:'当前会话为只读，未执行命令。'});return;}
   const command="Write-Output '本机合成夹具'";
   const done=()=>finish({answer:'原型回放：你允许了命令。没有执行任何真实程序。'});
   const denial=()=>finish({answer:'未执行命令。'});
   const key=c.id+'\n'+command;
   if(prototypeCommandGrants.has(key)){done();return;}
   setPendingStatus(job,'等待确认命令…');
   job.dismissDecision=window.turnRevision.showDecision({title:'允许执行此命令？',
    message:'命令意图：显示合成内容\n\n影响范围：只读夹具\n\n工作目录：当前示例项目\n\n所需权限：当前系统用户',
    proposed:command,detailTitle:'查看命令全文',choices:[['拒绝',denial],['允许一次',done],['允许类似',()=>{prototypeCommandGrants.add(key);done();}]],
    deny:denial,revise:feedback=>finish({answer:'命令未执行。用户意见：'+feedback+'\n这不是批准原命令。'})});
   return;
  }
  const visible=state.active===c.id;const follow=visible&&(readingEndPinned()||$('reader').scrollHeight-$('reader').scrollTop-$('reader').clientHeight<=2);
  if(mode==='failure'){job.retryCount=(job.retryCount||0)+1;const wait=Math.min(30,2**Math.min(job.retryCount-1,5));const countdown=remaining=>{if(requests.get(c.id)!==job)return;if(!remaining){finish();return;}setPendingStatus(job,'网络连接中断，'+remaining+' 秒后重试 · 第 '+job.retryCount+' 次');job.timers.push(setTimeout(()=>countdown(remaining-1),1000));};countdown(wait);record('network-retry',{attempt:job.retryCount});return;}
  if(mode==='program-failure'){t.incomplete=true;t.endReason='program';t.endedAt=new Date().toISOString();selected.forEach(e=>e.state='未完成，可重试');t.segments.push({kind:'activity',text:'本轮未完成：请求未完成',details:'请检查连接和请求内容后重试。',time:t.endedAt});}
  else if(mode==='decision'){
   t.incomplete=false;
   turnDecision.wait(t,{id:crypto.randomUUID(),question:'你想先看哪一种说明？',options:['一步步推导','先看例子'],draft:'',
    results:['正方形的四条边长度相同。周长是四条边之和，所以周长等于边长的四倍。','取一个具体例子：正方形边长为 3，周长就是 4 × 3 = 12。']});
  }
  else if(mode==='project-decision'||mode==='command-approval'){
   t.answer=decision.answer;t.incomplete=false;t.answeredAt=new Date().toISOString();
  }
  else {t.answer=DATA.playback.answer;t.answerHtml=DATA.playback.answerHtml.replace(/id="([^"]+)"/g,(_,id)=>'id="'+t.id+'-'+id+'"').replace(/data-block="([^"]+)"/g,(_,id)=>'data-block="'+t.id+'-'+id+'"').replace(/href="#([^"]+)"/g,(_,id)=>'href="#'+t.id+'-'+id+'"');t.incomplete=false;t.answeredAt=new Date().toISOString();t.segments.push({kind:'activity',text:'公式排版检查通过 · 回放完成',time:t.answeredAt});}
  finishComposerSteers(c,t,!t.incomplete);
  if(t.answeredAt)c.contextUsage={model:t.request.model,tokens:105};
  requests.delete(c.id);if(visible){running=null;setBusy(false);renderTurns();prototypeComposerModels.renderUsage($('context-usage'),conversationModel(c),c.contextUsage);if(follow){
   if(t.answeredAt&&!t.incomplete)scrollAnswerStart(t);else scrollEnd();
  }}renderTabs();if(activeView==='history')historyDialog.refresh();record('finish',{mode});
  if(visible&&!t.incomplete&&!t.decision)dispatchComposerQueue();
 };
 if(mode==='repair')job.timers.push(setTimeout(()=>{if(requests.get(c.id)===job){t.segments.push({kind:'activity',text:'正在校对公式 · 第 1 次自动修正',details:'现编回放：公式定界符未闭合，已请求修正。',time:new Date().toISOString()});if(state.active===c.id)renderTurns();}},900));
 if(mode==='compression')return replayCompression(c,job,finish);
 job.timers.push(setTimeout(finish,mode==='repair'?3200:playbackResponseMs));
}
function replayCompression(c,job,finish){
  // The lab replays a three-part run. Only the completion belongs to the saved turn.
  const phases=['正在压缩工作上下文（已完成 0/3）','正在压缩工作上下文（已完成 1/3）','正在压缩工作上下文（已完成 2/3）','正在合并分段摘要（1/1）'];
  if(job.continuation)phases.splice(1,0,phases[0]+' · 第 2 段：网络连接中断，1 秒后重试 · 第 1 次');
  const advance=index=>{
   if(requests.get(c.id)!==job)return;
   if(index===phases.length){
    (job.turn.segments??=[]).push({kind:'activity',text:'已压缩工作上下文 · 继续当前任务',time:new Date().toISOString()});
    setPendingStatus(job,'等待 AI 响应');
    if(!job.continuation&&state.active===c.id)renderTurns();
    job.timers.push(setTimeout(finish,playbackResponseMs));
    return;
   }
   setPendingStatus(job,phases[index]);
   job.timers.push(setTimeout(()=>advance(index+1),1100));
  };
  advance(0);
}
function stopConversation(id=state.active){
 const job=requests.get(id);if(!job)return;
 const owner=state.conversations.find(item=>item.id===id),turn=job.turn;
 finishComposerSteers(owner,turn,false);
 job.timers.forEach(clearTimeout);job.dismissDecision?.();
 const continuation=turn.decision?.confirmed&&turnDecision.interrupt(turn);
 turn.incomplete=true;turn.endReason='user';turn.endedAt=new Date().toISOString();
 (turn.segments??=[]).push({kind:'activity',text:'已停止。已完成的修改保留；可继续提问。',time:turn.endedAt});
 requests.delete(id);
 if(id===state.active){cancelReadingRestore();running=null;setBusy(false);renderTurns();status(continuation?'':'已停止；本轮已保留，可继续提问。');}
 renderTabs();record('stop',{id});
}
function newConversation(){
 saveReading();
 const reusable=item=>item.title==='新对话'&&item.draft===''&&!item.turns.length&&!item.entries.length&&
  !item.bookmarks?.length&&!item.prototypeAttachments?.length&&!item.prototypeFollowUps?.length&&!item.lastSentAt&&!item.branchSource&&!item.inheritedContext&&!item.reading?.top&&
  !item.reading?.anchor&&item.permission==='完全访问'&&!item.modelPreferenceExplicit&&
  (!item.model||item.model===defaultModel())&&(!item.effort||item.effort===defaultEffort())&&
  !requests.has(item.id)&&!state.conversations.some(child=>child.branchSource?.parentId===item.id);
 if(activeView===state.active&&reusable(current())){
  $('composer').focus();
  return;
 }
 let c=state.conversations.find(reusable);
 if(!c){
  c={id:crypto.randomUUID(),title:'新对话',updatedAt:new Date().toISOString(),turns:[],entries:[],next:1,draft:'',permission:'完全访问',...(catalogProvider?{model:defaultModel(),effort:defaultEffort()}:{})};
  state.conversations.push(c);record('new-conversation');
 }
 openConversation(c.id);$('composer').focus();
}
function search(){
 searchQuery=windowsOrdinalQuery($('search-input').value);
 matchIndex=0;refreshSearchMatches();showMatch();
}
function searchableAnswer(turn){
 const revision=turn.readingRevisions?.at(-1);
 if(!Array.isArray(revision?.rows)||!window.turnRevision)return turn.answer;
 const saved=searchAnswers.get(turn);
 if(saved?.revision===revision&&saved.original===turn.answer)return saved.text;
 const text=window.turnRevision.snapshot(turn);
 searchAnswers.set(turn,{revision,original:turn.answer,text});
 return text;
}
function refreshSearchMatches(){
 const previous=matches[matchIndex]?.id;
 matches=searchQuery?current().turns.filter(turn=>searchQuery(turn.question)||searchQuery(searchableAnswer(turn))):[];
 matchIndex=Math.max(0,matches.findIndex(turn=>turn.id===previous));
 updateSearchCount();
}
function updateSearchCount(){
 $('search-count').textContent=matches.length?(matchIndex+1)+'/'+matches.length:'0';
}
function showMatch(){
 if(!matches.length)return;
 matchIndex=(matchIndex+matches.length)%matches.length;
 updateSearchCount();
 const turn=matches[matchIndex];if(revealFoldedTurn(turn))renderTurns();scrollToReadingTarget($(turn.id),'nearest');saveReading();
}
const tabTitleSegments = new Intl.Segmenter('zh',{granularity:'grapheme'});
function titleCharacters(title){return [...tabTitleSegments.segment(title)].map(part=>part.segment);}
function tabTitle(title){const chars=titleCharacters(title);return chars.length<=30?title:chars.slice(0,29).join('')+'…';}
function recentMenuTitle(title){const chars=titleCharacters(title);return chars.slice(0,15).join('')+(chars.length>15?'…':'');}
function renderTabs(){
 state.openTabs=openTabs;state.activeView=activeView;const root=$('workspace-tabs');
 for(const tab of [...root.children])if(!openTabs.includes(tab.dataset.tab))tab.remove();
 openTabs.forEach((id,index)=>{
  const c=state.conversations.find(c=>c.id===id),title=c?.title||(id==='settings'?'AI 设置':relationId(id)!=null?'会话关系':'AI 会话历史');
  let tab=[...root.children].find(t=>t.dataset.tab===id);
  if(!tab){tab=document.createElement('div');tab.className='app-tab';tab.setAttribute('role','tab');tab.tabIndex=0;tab.dataset.tab=id;tab.innerHTML='<span class="tab-label"></span><button data-close-tab="'+esc(id)+'">'+ICON_CLOSE+'</button>';}
  tab.setAttribute('aria-selected',String(activeView===id));tab.title=title;
  const busy=c&&(requests.has(id)||conversationStorage.loaded(c)&&c.turns.some(t=>t.decision));
  const lamp=tab.querySelector('.thinking-dot');
  if(busy&&!lamp)tab.insertAdjacentHTML('afterbegin','<span class="thinking-dot" aria-hidden="true"></span>');
  else if(!busy&&lamp)lamp.remove();
  const label=tab.querySelector('.tab-label'),displayTitle=tabTitle(title);if(label.textContent!==displayTitle)label.textContent=displayTitle;
  tab.querySelector('button').setAttribute('aria-label','关闭 '+title);
  if(root.children[index]!==tab)root.insertBefore(tab,root.children[index]||null);
 });
}
function showView(id,fromHeader=false){
 stopReaderAutoScroll();branchNavigation.close();branchNavigation.rememberGraph();
 if(activeView==='history')historyDialog.commit();if(activeView===state.active)saveReading();
 activeView=id;if(!openTabs.includes(id))openTabs.push(id);
 const graph=relationId(id);
 $('chat').hidden=toolTab(id);$('settings').hidden=id!=='settings';$('history').hidden=id!=='history';
 $('relations-view').hidden=graph==null;$('closed').hidden=!!openTabs.length;
 if(id==='history')historyDialog.open(!fromHeader);if(graph!=null)branchNavigation.renderGraph(graph);
 renderTabs();persist();
}
function openConversation(id){if(!state.conversations.some(c=>c.id===id))return;commitAnnotation();state.documentTargetID=documentTargetID=null;saveReading();if(state.active!==id){$('search-input').value='';findOffset=0;searchQuery=null;matches=[];matchIndex=0;updateSearchCount();}state.active=id;showView(id);renderConversation();record('open-conversation',{id});}
function closeTab(id){if(id===activeView&&id===state.active)saveReading();if(id==='history')historyDialog.commit();const graph=relationId(id);if(graph!=null)branchNavigation.closeGraph(graph);stopConversation(id);window.turnRevision?.closeConversation(id);openTabs=openTabs.filter(x=>x!==id);if(activeView===id){const next=openTabs.at(-1);if(next){if(toolTab(next))showView(next);else openConversation(next);}else{activeView=null;$('chat').hidden=$('history').hidden=$('settings').hidden=$('relations-view').hidden=true;$('closed').hidden=false;}}renderTabs();if(activeView==='history')historyDialog.refresh();
 if(documentTargetID===id){
  if(annotationOwner?.id===id)commitAnnotation();
  state.documentTargetID=documentTargetID=null;renderPDFPins();refreshSourcePins?.();
 }
 const closed=state.conversations.find(c=>c.id===id);
 if(persist()&&closed&&!requests.has(id))conversationStorage.release(closed);
}
function showSettings(){closePopups(true);showView('settings');}
function showChat(){openConversation(state.active);}
function showHistory(){closePopups(true);showView('history');}
let aiMenuMode=false,aiMenuReturn=null,aiMenuPointerReturn=null,recentTooltipTimer=0,recentTooltipRow=null;
function showAiMenu(){
 const button=$('ai-menu-button'),menu=$('ai-menu');
 if(!menu.hidden){hideAiMenu();return;}
 if(!aiMenuMode){
  aiMenuReturn=aiMenuPointerReturn||document.activeElement;
  if(aiMenuReturn===button)aiMenuReturn=document.querySelector('.app');
 }
 aiMenuPointerReturn=null;aiMenuMode=true;
 menu.querySelectorAll('[data-recent]').forEach(row=>row.remove());
 const recent=recentConversations(state.conversations,6);
 $('ai-recent').disabled=recent.length<=5;
 $('ai-recent').insertAdjacentHTML('beforebegin',recent.slice(0,5).map(recentRow).join(''));
 const r=button.getBoundingClientRect();
 menu.hidden=false;menu.style.top=r.bottom+'px';menu.style.left=r.left+'px';
 button.setAttribute('aria-expanded','true');button.focus({preventScroll:true});
}
function hideRecentTooltip(){
 clearTimeout(recentTooltipTimer);recentTooltipRow?.removeAttribute('aria-describedby');recentTooltipRow=null;
 $('ai-history-tooltip').hidden=true;
}
function hideRecent(){
 hideRecentTooltip();$('ai-history-menu').hidden=true;$('ai-recent').setAttribute('aria-expanded','false');
}
function hideAiMenu(keepMode=false){
 hideRecent();$('ai-menu').hidden=true;$('ai-menu-button').setAttribute('aria-expanded','false');
 if(!keepMode){aiMenuMode=false;aiMenuReturn=null;aiMenuPointerReturn=null;}
}
function showRecent(){
 if($('ai-recent').disabled)return;
 const menu=$('ai-history-menu'),button=$('ai-recent');
 button.focus({preventScroll:true});
 if(!menu.hidden)return;
 menu.innerHTML=recentConversations(state.conversations,Infinity).slice(5).map(recentRow).join('');
 const r=button.getBoundingClientRect();menu.hidden=false;
 const left=r.right-1+menu.offsetWidth<=innerWidth?r.right-1:Math.max(0,r.left-menu.offsetWidth+1);
 menu.style.left=left+'px';menu.style.top=Math.max(0,Math.min(r.top,innerHeight-menu.offsetHeight))+'px';
 button.setAttribute('aria-expanded','true');
}
function recentRow(c){
  const clipped=recentMenuTitle(c.title);
  const label=clipped===c.title?esc(clipped):esc(clipped.slice(0,-1))+'<span class="recent-overflow">…</span>';
  return '<button role="menuitem" tabindex="-1" data-recent="'+esc(c.id)+'" data-full-title="'+esc(c.title)+'" data-sent="'+esc(time(lastSend(c)))+'">'+label+'</button>';
}
function enterRecentTooltip(row,event){
 hideRecentTooltip();
 if(!row?.dataset.recent||event.pointerType==='touch')return;
 const location={x:event.clientX,y:event.clientY};recentTooltipRow=row;
 recentTooltipTimer=setTimeout(()=>{
  if(recentTooltipRow!==row||!row.getClientRects().length)return;
  const tip=$('ai-history-tooltip');
  tip.firstElementChild.textContent=row.dataset.fullTitle;
  tip.lastElementChild.textContent='最后发送：'+row.dataset.sent;
  tip.hidden=false;row.setAttribute('aria-describedby',tip.id);
  tip.style.left=Math.max(0,Math.min(location.x+12,innerWidth-tip.offsetWidth-3))+'px';
  tip.style.top=Math.max(0,Math.min(location.y+18,innerHeight-tip.offsetHeight-3))+'px';
 },1000);
}
function handleAiMenuKeys(e){
 if(!aiMenuMode||e.altKey||e.ctrlKey||e.metaKey)return false;
 const main=$('ai-menu'),recent=$('ai-history-menu'),parent=$('ai-recent'),entry=$('ai-menu-button');
 let scope=recent.hidden?main:recent;
 if(e.key==='Escape'){
  if(!recent.hidden){hideRecent();parent.focus({preventScroll:true});}
  else if(!main.hidden){hideAiMenu(true);entry.focus({preventScroll:true});}
  else{const saved=aiMenuReturn;hideAiMenu();(saved?.isConnected?saved:document.querySelector('.app'))?.focus({preventScroll:true});}
  return true;
 }
 if(main.hidden)return false;
 if(e.key==='ArrowLeft'&&!recent.hidden){hideRecent();parent.focus({preventScroll:true});return true;}
 if(e.key==='ArrowRight'&&document.activeElement===parent){showRecent();scope=recent;}
 else if(!['ArrowDown','ArrowUp'].includes(e.key))return false;
 if(scope===recent&&document.activeElement===parent&&e.key==='ArrowUp'){hideRecent();scope=main;}
 const rows=[...scope.querySelectorAll('button:enabled')],i=rows.indexOf(document.activeElement);
 const step=e.key==='ArrowUp'?-1:1;
 if(rows.length)rows[i<0?(step>0?0:rows.length-1):(i+step+rows.length)%rows.length].focus({preventScroll:true});
 return true;
}
$('workspace-tabs').onclick=e=>{
 const close=e.target.closest('[data-close-tab]');
 if(close){closeTab(close.dataset.closeTab);return;}
 const tab=e.target.closest('[data-tab]');
 if(!tab||(e.target===tab&&e.detail>0))return;
 const id=tab.dataset.tab;
 if(toolTab(id)){showView(id,true);if(id==='history'||relationId(id)!=null)tab.focus({preventScroll:true});}
 else {openConversation(id);tab.focus({preventScroll:true});}
};
$('workspace-tabs').onmousedown=e=>{if(e.button===1&&e.target.closest('[data-tab]'))e.preventDefault();};
$('workspace-tabs').onauxclick=e=>{if(e.button!==1)return;const tab=e.target.closest('[data-tab]');if(tab){e.preventDefault();closeTab(tab.dataset.tab);}};
$('workspace-tabs').onkeydown=e=>{if((e.key==='Enter'||e.key===' ')&&e.target.dataset.tab){e.preventDefault();e.target.click();}};
let renamingConversation=null;
$('workspace-tabs').ondblclick=e=>{
 const tab=e.target.closest('[data-tab]');if(!tab||e.target.closest('[data-close-tab]'))return;
 const conversation=state.conversations.find(c=>c.id===tab.dataset.tab);if(!conversation)return;
 e.preventDefault();renamingConversation=conversation.id;$('rename-title').value=conversation.title;$('rename-save').disabled=!conversation.title.trim();
 $('rename-dialog').showModal();window.fitRenamePrompt?.();$('rename-title').focus();$('rename-title').select();
};
$('rename-title').oninput=()=>{$('rename-save').disabled=!$('rename-title').value.trim();};
$('rename-cancel').onclick=()=>$('rename-dialog').close();
$('rename-form').onsubmit=e=>{
 e.preventDefault();const title=$('rename-title').value.trim();if(!title)return;
 const conversation=state.conversations.find(c=>c.id===renamingConversation);if(conversation){conversation.title=title;renderTabs();record('rename-conversation',{id:conversation.id,title});}
 $('rename-dialog').close();
};
$('ai-menu-button').addEventListener('pointerdown',()=>{aiMenuPointerReturn=document.activeElement;});
$('ai-menu-button').onclick=showAiMenu;
$('ai-new').onclick=()=>{hideAiMenu();newConversation();};
$('ai-settings').onclick=()=>{hideAiMenu();showSettings();};
$('ai-recent').onclick=showRecent;
$('ai-recent').addEventListener('pointerenter',e=>{if(e.pointerType!=='touch'&&!$('ai-menu').hidden)showRecent();});
for(const id of ['ai-new','ai-settings'])$(id).addEventListener('pointerenter',e=>{
 if(e.pointerType!=='touch'&&!$('ai-menu').hidden){hideRecent();$(id).focus({preventScroll:true});}
});
$('ai-menu').addEventListener('pointerover',e=>{
 const item=e.target.closest('[data-recent],[data-manage]');
 if(!item)return;
 hideRecent();item.focus({preventScroll:true});enterRecentTooltip(item,e);
});
$('ai-menu').addEventListener('pointerout',hideRecentTooltip);
$('ai-menu').addEventListener('click',e=>{
 const item=e.target.closest('[data-recent],[data-manage]');
 if(!item)return;
 hideAiMenu();
 if(item.dataset.recent){openConversation(item.dataset.recent);document.querySelector('.app')?.focus({preventScroll:true});}else showHistory();
});
$('ai-history-menu').addEventListener('pointerover',e=>{
 const row=e.target.closest('[data-recent]');
 if(row!==e.relatedTarget?.closest?.('[data-recent]'))enterRecentTooltip(row,e);
});
$('ai-history-menu').addEventListener('pointerout',e=>{
 if(e.target.closest('[data-recent]')!==e.relatedTarget?.closest?.('[data-recent]'))hideRecentTooltip();
});
$('ai-history-menu').addEventListener('pointerdown',e=>{
 const button=e.target.closest('button:enabled');if(!button)return;
 hideRecentTooltip();button.focus({preventScroll:true});
});
$('ai-history-menu').onclick=e=>{
 const b=e.target.closest('button');if(!b)return;
 hideAiMenu();
 if(b.hasAttribute('data-manage'))showHistory();
 else if(b.dataset.recent){openConversation(b.dataset.recent);document.querySelector('.app')?.focus({preventScroll:true});}
};
function openLab(){$('provenance').textContent=DATA.provenance;$('lab-transcripts').textContent='合成示例问题：\n'+DATA.turns.map(t=>t.question).join('\n\n')+'\n\n预编续答：\n'+DATA.playback.answer;$('lab-events').textContent=JSON.stringify(state.events,null,2);$('lab').showModal();}
async function copy(text){try{await navigator.clipboard.writeText(text);}catch{$('copy-text').value=text;$('copy-dialog').showModal();$('copy-text').select();}closePopups();}
function mdMath(text){return text.replace(/\\\[([\s\S]*?)\\\]/g,(_,s)=>'$$\n'+s.trim()+'$$\n').replace(/\\\(([\s\S]*?)\\\)/g,(_,s)=>' $'+s.trim()+'$ ');}
$('entries').addEventListener('input',e=>{const id=e.target.dataset.question;if(id){const n=current().entries.find(e=>e.id===id);n.question=e.target.value;if(editing===id)$('annotation-input').value=n.question;persist();}});
$('entries').addEventListener('change',e=>{const id=e.target.dataset.select;if(id){current().entries.find(e=>e.id===id).selected=e.target.checked;updateComposerAction();record('select-entry',{id,selected:e.target.checked});}});
$('entries').addEventListener('click',e=>{
 if(e.target.closest('.entry-title'))$('entries').focus({preventScroll:true});
 const b=e.target.closest('[data-remove]');
 if(b){
  if(document.activeElement===b)b.blur();
  removeEntry(b.dataset.remove);
 }
});
$('annotation-input').oninput=()=>{const e=annotationOwner?.entries.find(e=>e.id===editing);if(!e)return;e.question=$('annotation-input').value;const field=$('entries').querySelector('[data-question="'+e.id+'"]');if(field)field.value=e.question;if(annotationCanDrag){resetAnnotationDelete();sizeAnswerAnnotation();positionEditor();}updateAnnotationDeleteHint();persist();};
$('send-annotation').onclick=()=>confirmAnnotation(editing);
let deleteKeyboardAt=0;
$('delete-annotation').onclick=event=>{const e=annotationOwner?.entries.find(entry=>entry.id===editing);if(!e||protectedAnnotation(e))return;if(annotationCanDrag){if(annotationDeleteArmed)removeEntry(editing,annotationOwner);else{annotationDeleteArmed=true;$('annotation-delete-hint').hidden=false;positionAnnotationDeleteHint();}return;}if(event.detail!==0){deleteKeyboardAt=0;return;}const now=Date.now();if(now-deleteKeyboardAt<=500){deleteKeyboardAt=0;removeEntry(editing,annotationOwner);}else deleteKeyboardAt=now;};
$('delete-annotation').onkeydown=event=>{
 if(event.isComposing||event.metaKey||!['Enter',' '].includes(event.key))return;
 event.preventDefault();event.stopPropagation();
 if(!event.repeat)event.currentTarget.click();
};
$('delete-annotation').onblur=()=>{deleteKeyboardAt=0;};
$('delete-annotation').ondblclick=()=>{if(annotationCanDrag)return;deleteKeyboardAt=0;removeEntry(editing,annotationOwner);};
function canReferenceTurn(turn){
 return !!turn&&running?.turn.id!==turn.id&&
  (!turnEnd(turn).incomplete||!!turn.endedAt&&['user','program'].includes(turn.endReason));
}
function canReviseTurn(turn){
 return !!turn&&!turn.incomplete&&turn.endReason!=='input'&&!turn.decision&&running?.turn.id!==turn.id;
}
function showContextAt(menu,x,y,centered=false,fromPointer=false){
 const focus=document.activeElement;
 menu.returnFocus=focus===$('reader')||focus.closest('.turn-footer,.answer table')?focus:$('reader');
 menu.tablePointer=false;
 menu.routesKeysThroughSource=fromPointer&&!answerMarking;
 menu.readingOwner=null;
 menu.readingOffset=$('reader').scrollTop;
 menu.hidden=false;
 const {width,height}=menu.getBoundingClientRect();
 const left=centered?x-width/2:x+width<=innerWidth?x:x-width;
 const top=centered?y-height/2:y+height<=innerHeight?y:y-height;
 menu.style.left=Math.max(0,Math.min(left,innerWidth-width))+'px';
 menu.style.top=Math.max(0,Math.min(top,innerHeight-height))+'px';
}
const answersWithReadingMenuLineHeight=new WeakSet();
function showAnswerMenu(ctx,x,y,centered,target,fromPointer=false){
 const turn=current().turns.find(turn=>turn.id===ctx.turn);
 closePopups();context=ctx;
 $('stop-answer-marking').hidden=!answerMarking;
 const answer=target.closest('.answer');
 if(target.closest('table')&&answer)answersWithReadingMenuLineHeight.add(answer);
 $('answer-menu').classList.toggle('reading-line-box',answersWithReadingMenuLineHeight.has(answer));
 const revisable=canReviseTurn(turn);
 for(const id of ['revision-menu-divider','revise-here','revision-ai','revision-history'])$(id).hidden=!revisable;
 const canReference=canReferenceTurn(turn);
 $('annotate').disabled=!canReference;
 const sessions=annotationTargets();
 renderAnnotationTargets($('annotate'),sessions,chooseAnnotationTarget);
 for(const button of $('answer-menu').querySelectorAll('button[data-annotation-target]'))button.disabled=!canReference;
 $('branch-conversation').disabled=!canReference||!ctx.selected||!!running;
 $('copy-selection').disabled=!ctx.selected;
 const menu=$('answer-menu');
 showContextAt(menu,x,y,centered,fromPointer);
 menu.readingOwner=answer;
}
function showReplyFooterMenu(footer,x,y,fromPointer=false){
 const id=footer.closest('.turn')?.id,turn=current().turns.find(turn=>turn.id===id);
 if(!canReviseTurn(turn))return;
 closePopups();context={turn:id};
 const menu=$('reply-footer-menu'),focus=document.activeElement;
 showContextAt(menu,x,y,false,fromPointer);menu.returnFocus=focus;
 const source=getSelection()?.anchorNode;
 menu.readingOwner=(source?.nodeType===Node.TEXT_NODE?source.parentElement:source)?.closest('.answer,.question');
}
const composerContextField=$('composer');
const composerContextMenu=$('composer-edit-menu');
function showComposerEditMenu(x,y,fromPointer=false){
 closePopups();
 const selected=composerContextField.selectionStart!==composerContextField.selectionEnd;
 $('composer-cut').disabled=$('composer-copy').disabled=!selected;
 $('composer-paste').disabled=!navigator.clipboard?.readText;
 showContextAt(composerContextMenu,x,y,false,fromPointer);
 composerContextMenu.returnFocus=composerContextField;
}
let composerContextButton=null;
composerContextField.addEventListener('mousedown',event=>{
 const controlClick=event.button===0&&event.ctrlKey&&!event.altKey&&!event.metaKey&&!event.shiftKey;
 if(event.button!==2&&!controlClick)return;
 event.preventDefault();
 composerContextField.focus({preventScroll:true});
 composerContextButton=event.button;
});
composerContextField.addEventListener('contextmenu',event=>event.preventDefault());
document.addEventListener('mouseup',event=>{
 if(event.button!==composerContextButton)return;
 composerContextButton=null;
 if(event.target!==composerContextField)return;
 const cursor=document.caretPositionFromPoint?.(event.clientX,event.clientY);
 if(cursor?.offsetNode===composerContextField){
  const {selectionStart:start,selectionEnd:end}=composerContextField;
  const caret=cursor.getClientRect();
  const onLine=caret&&event.clientY>=caret.top&&event.clientY<caret.bottom;
  const inside=start!==end&&onLine&&(cursor.offset>start&&cursor.offset<end||
   cursor.offset===start&&event.clientX>=caret.x||cursor.offset===end&&event.clientX<caret.x);
  if(!inside)composerContextField.setSelectionRange(cursor.offset,cursor.offset);
 }
 showComposerEditMenu(event.clientX,event.clientY,true);
});
composerContextField.addEventListener('keydown',event=>{
 if(event.isComposing||event.altKey||event.ctrlKey||event.metaKey||
    !(event.key==='ContextMenu'||event.key==='F10'&&event.shiftKey))return;
 event.preventDefault();
 const box=composerContextField.getBoundingClientRect();
 showComposerEditMenu(box.left,box.bottom);
});
for(const command of ['cut','copy'])$('composer-'+command).onclick=()=>{
 hideReadingMenus();
 composerContextField.focus({preventScroll:true});
 document.execCommand(command);
};
$('composer-paste').onclick=async()=>{
 hideReadingMenus();
 const conversation=current(),{value,selectionStart,selectionEnd}=composerContextField;
 try{
  const text=await navigator.clipboard.readText();
  if(current()===conversation&&document.activeElement===composerContextField&&composerContextField.value===value&&
     composerContextField.selectionStart===selectionStart&&composerContextField.selectionEnd===selectionEnd)
   document.execCommand('insertText',false,text);
 }catch{status('无法读取剪贴板。');}
};
class ReadingKeyboardContextEvent extends MouseEvent {}
function answerImageAt(target){
 return target.closest('.answer img')||target.closest('.answer [data-picture-status]')?.querySelector('img');
}
function prepareAnswerContext(e,preserveSelection=false){
 const keyboard=e instanceof ReadingKeyboardContextEvent;
 const equation=!keyboard&&e.target.closest('.equation-number,.math[data-display="true"]')
  ?.closest('.answer .equation')?.querySelector(':scope > .math');
 const image=!keyboard&&answerImageAt(e.target);
 const atom=equation||image;
 if(atom){
  const selection=window.getSelection(),range=document.createRange();
  range.selectNode(atom);selection?.removeAllRanges();selection?.addRange(range);
 }
 const ctx=targetContext(atom||e.target,atom||keyboard||preserveSelection?null:e,!keyboard);
 if(!ctx)return null;
 if(ctx.tableObject){
  const range=document.createRange(),table=e.target.closest('table'),selection=getSelection();
  range.selectNode(table);selection?.removeAllRanges();selection?.addRange(range);
 }else if(!keyboard&&ctx.preview?.kind==='formula')showWholeFormulaSelection(equation||e.target,true);
 return ctx;
}
let pointerReadingContext, translatedControlContext, headingPress;
const scopedReadingSelections=new WeakMap();
function readingSelectionOwner(node){
 const element=node?.nodeType===Node.ELEMENT_NODE?node:node?.parentElement;
 return element?.closest('.answer,[data-question-citation],.question-text');
}
function rememberReadingSelection(){
 const selection=getSelection(),anchor=selection.anchorNode,focus=selection.focusNode;
 const owner=readingSelectionOwner(anchor);
 if(!owner||owner!==readingSelectionOwner(focus)||!$('reader').contains(owner))return;
 if(selection.isCollapsed)scopedReadingSelections.delete(owner);
 else scopedReadingSelections.set(owner,[anchor,selection.anchorOffset,focus,selection.focusOffset]);
}
// Measure each visual line only in selected prose. Inline TeX contributes
// its full box to the line even when only adjacent text is selected.
const multilineSelection=new Set();
function selectedFencePath(pre,range,leading,trailing){
 const text=pre.querySelector('code')?.firstChild;
 if(text?.nodeType!==Node.TEXT_NODE)return '';
 const part=document.createRange();part.selectNodeContents(text);
 if(text===range.startContainer)part.setStart(text,range.startOffset);
 if(text===range.endContainer)part.setEnd(text,range.endOffset);
 const bounds=pre.getBoundingClientRect(),lines=[];
 // Chromium supplies a zero-width rectangle for each selected hard break.
 for(const rect of part.getClientRects()){
  let line=lines.at(-1);
  if(!line||line.top!==rect.top)lines.push(line={top:rect.top,left:rect.left,right:rect.left,hard:false});
  line.right=Math.max(line.right,rect.right);
  if(!rect.width)line.hard=true;
 }
 return lines.map((line,i)=>{
  const extra=leading&&!i?10:0;
  const interior=(leading||i>0)&&i<lines.length-1;
  const h=extra+(interior||line.left===line.right?23:16.27);
  const x=line.left-bounds.left,y=line.top-bounds.top+14-extra;
  const w=line.right-line.left+(line.hard||trailing&&i===lines.length-1?7:0);
  return 'M'+x+' '+y+'h'+w+'v'+h+'H'+x+'Z';
 }).join('');
}
function selectedLinePath(p,range,leading,trailing,afterFence){
 const bounds=p.getBoundingClientRect(),rows=[];
 const root=p.querySelector(':scope > .reading-list-prose-ink')||p;
 const hasMath=!!root.querySelector('.math');
 const add=(rect,y,formula,selected)=>{
  let row=rows.at(-1);
  if(!row||Math.abs(row.y-y)>1){
   const top=y-(hasMath?18.45:22.177);
   rows.push(row={y,top,bottom:top+(hasMath?23.4:28.125),left:Infinity,right:-Infinity});
  }
  if(formula){
   row.top=Math.min(row.top,rect.top);
   row.bottom=Math.max(row.bottom,rect.bottom);
  }
  if(selected){row.left=Math.min(row.left,rect.left);row.right=Math.max(row.right,rect.right);}
 };
 function visit(parent,code=null){
  for(const node of parent.childNodes){
   const selected=range.intersectsNode(node);
   if(node.nodeType===Node.TEXT_NODE){
    if(!selected)continue;
    const part=document.createRange();part.selectNodeContents(node);
    if(range.startContainer===node)part.setStart(node,range.startOffset);
    if(range.endContainer===node)part.setEnd(node,range.endOffset);
    for(const rect of part.getClientRects())if(rect.width)add(rect,rect.top+(code?13:18),false,true);
   }else if(node.matches?.('.code-flow')){
    if(!selected)continue;
    // A wrapped background extends past the text. Only the two outer
    // spaces participate in selection, even when a space wraps by itself.
    const startsInside=node.contains(range.startContainer),endsInside=node.contains(range.endContainer);
    if(startsInside&&endsInside){
     if(!visit(node))return false;
     continue;
    }
    const lines=node.getClientRects();
    if(!lines.length)continue;
    if(!startsInside&&!endsInside){
     for(const rect of lines)if(rect.width)add(rect,rect.top+13,false,true);
     continue;
    }
    const first=lines[0],last=lines[lines.length-1];
    const padding=parseFloat(getComputedStyle(node.firstElementChild).paddingLeft);
    if(!startsInside)add({left:first.left,right:first.left+padding},first.top+13,false,true);
    if(!visit(node))return false;
    if(!endsInside)add({left:last.right-padding,right:last.right},last.top+13,false,true);
   }else if(node.matches?.('strong,em,s,code,button.file-link')){
    if(!visit(node,node.matches('code')?node:code))return false;
   }else{
    if(!node.matches?.('.math[data-display=false]:not(.wrapped-math)'))return false;
    const strut=node.querySelector('.katex-html > .base > .strut');
    if(!strut)return false;
    add(node.getBoundingClientRect(),strut.getBoundingClientRect().bottom+
        (parseFloat(getComputedStyle(strut).verticalAlign)||0),true,selected);
   }
  }
  return true;
 }
 if(!visit(root))return '';
 if(leading&&rows.length){
  const row=rows[0];
  row.top-=afterFence?14:10;
  if(!hasMath||rows.length>1)row.bottom=Math.max(row.bottom,row.top+(afterFence?42.125:38.125));
 }
 if(trailing&&rows.length)rows.at(-1).right+=9;
 return rows.filter(row=>row.right>row.left).map(row=>
  'M'+(row.left-bounds.left)+' '+(row.top-bounds.top+14)+'h'+(row.right-row.left)+'v'+(row.bottom-row.top)+'H'+(row.left-bounds.left)+'Z'
 ).join('');
}
function updateSelectedLines(range){
 const paths=new Map();
 const paragraph=node=>(node?.nodeType===Node.ELEMENT_NODE?node:node?.parentElement)?.closest('.answer:is(.has-inline-math,.has-inline-code,.has-fence) .passage-body > :is(p,pre)');
 const first=paragraph(range?.startContainer),last=paragraph(range?.endContainer);
 if(first&&last&&(first!==last||first.matches('pre')||first.querySelector('.math')||first.closest('.has-inline-code'))){
  const end=last.closest('.passage');
  for(let passage=first.closest('.passage');passage;passage=passage.nextElementSibling){
   const p=passage.querySelector(':scope > .passage-body > :is(p,pre)');
   if(p&&range.intersectsNode(p)){
    const path=p.matches('pre')?selectedFencePath(p,range,p!==first,p!==last):
     selectedLinePath(p,range,p!==first,p!==last,passage.previousElementSibling?.matches('.passage:has(> .passage-body > pre)'));
    if(path)paths.set(p,path);
   }
   if(passage===end)break;
  }
 }
 for(const p of multilineSelection)if(!paths.has(p)){
  p.classList.remove('line-selection');p.style.removeProperty('--line-path');
  multilineSelection.delete(p);
 }
 for(const [p,path] of paths){
  p.classList.add('line-selection');p.style.setProperty('--line-path','path("'+path+'")');
  multilineSelection.add(p);
 }
}

let selectedMathParagraph=null;
function updateMathSelection(range){
 const ancestor=range?.commonAncestorContainer;
 const element=ancestor?.nodeType===Node.ELEMENT_NODE?ancestor:ancestor?.parentElement;
 const paragraph=element?.closest('.answer .passage-body > p');
 const formulas=paragraph?.querySelectorAll('.math[data-display="false"]');
 let box=null;
 if(formulas?.length&&!paragraph.querySelector('.wrapped-math,input,textarea,img')){
  const strut=paragraph.querySelector('.math .katex-html > .base > .strut');
  if(strut){
   const baseline=strut.getBoundingClientRect().bottom+(parseFloat(getComputedStyle(strut).verticalAlign)||0);
   const bounds=paragraph.getBoundingClientRect(),selected=range.getBoundingClientRect();
   let top=baseline-18.45,bottom=baseline+4.95,sharedBaseline=true;
   for(const formula of formulas){
    const rect=formula.getBoundingClientRect();
    if(rect.top>baseline||rect.bottom<baseline){sharedBaseline=false;break;}
    top=Math.min(top,rect.top);
    bottom=Math.max(bottom,rect.bottom);
   }
   // Chromium reserves 20 px above and 8.125 below the baseline even
   // when only one edge of the formula exceeds the regular line.
   const singleLine=Math.max(20,baseline-top)+Math.max(8.125,bottom-baseline);
   if(sharedBaseline&&selected.width&&bounds.height<=singleLine+0.1&&
      [...range.getClientRects()].every(rect=>rect.bottom>=top&&rect.top<=bottom)){
    box=[selected.left-bounds.left,top-bounds.top,selected.width,bottom-top];
   }
  }
 }
 if(!box||multilineSelection.size)updateSelectedLines(box?null:range);
 if(selectedMathParagraph&&(!box||selectedMathParagraph!==paragraph)){
  selectedMathParagraph.classList.remove('math-selection');
  for(const key of ['left','top','width','height'])selectedMathParagraph.style.removeProperty('--selection-'+key);
  selectedMathParagraph=null;
 }
 if(box){
  selectedMathParagraph=paragraph;
  paragraph.classList.add('math-selection');
  ['left','top','width','height'].forEach((key,i)=>paragraph.style.setProperty('--selection-'+key,box[i]+'px'));
 }
}
let selectedEquationRows=new Set();
document.addEventListener('selectionchange',()=>{
 rememberReadingSelection();
 const selection=getSelection(),owner=readingSelectionOwner(selection.anchorNode);
 const range=selection.rangeCount&&!selection.isCollapsed&&owner?.matches('.answer')&&
  owner==readingSelectionOwner(selection.focusNode)?selection.getRangeAt(0):null;
 updateMathSelection(range);
 const ancestor=range?.commonAncestorContainer;
 const element=ancestor?.nodeType===Node.ELEMENT_NODE?ancestor:ancestor?.parentElement;
 const equation=element?.closest('.equation');
 if(!equation&&ancestor?.nodeType!==Node.ELEMENT_NODE&&!selectedEquationRows.size)return;
 const rows=new Set();
 if(range)for(const row of equation?[equation]:element.querySelectorAll('.equation')){
  const formula=row.querySelector(':scope > .math[data-display="true"]');
  if(formula&&range.intersectsNode(formula))rows.add(row);
 }
 for(const row of selectedEquationRows)if(!rows.has(row))row.classList.remove('reading-selected');
 for(const row of rows)if(!selectedEquationRows.has(row))row.classList.add('reading-selected');
 selectedEquationRows=rows;
});
$('reader').addEventListener('focusout',event=>{
 if(!$('reader').contains(event.relatedTarget))rememberReadingSelection();
});
function focusReadingForContext(target){
 const reader=$('reader');
 const owner=readingSelectionOwner(target),selection=getSelection();
 rememberReadingSelection();
 if(document.activeElement!==reader)reader.focus({preventScroll:true});
 if(!owner||(readingSelectionOwner(selection.anchorNode)===owner&&readingSelectionOwner(selection.focusNode)===owner))return;
 const saved=scopedReadingSelections.get(owner);
 const valid=(node,offset)=>owner.contains(node)&&offset<=(node.nodeType===Node.TEXT_NODE?node.length:node.childNodes.length);
 if(saved&&valid(saved[0],saved[1])&&valid(saved[2],saved[3]))selection.setBaseAndExtent(...saved);
 else selection.removeAllRanges();
}
function readingContextTarget(target){
 return target.closest('.answer .passage,.revision-row,.turn-footer:not(.folded),[data-question-citation],.question-text');
}
function tableContextHit(event){
 const wrap=event.target.closest('.answer .table-wrap'),table=wrap?.querySelector(':scope > table');
 if(!table)return null;
 const box=wrap.getBoundingClientRect();
 const rail=event.target===wrap&&wrap.scrollWidth>wrap.clientWidth&&event.clientY>=box.top+wrap.clientHeight;
 // The revision editor owns its table body. The viewport still owns its scroll rail.
 if(!rail&&wrap.closest('.revision-row'))return null;
 return {table,wrap,rail,x:event.clientX-box.left};
}
function prepareTableContext(event,hit){
 hit.table.tabIndex=-1;
 (hit.rail?$('reader'):hit.table).focus({preventScroll:true});
 const selection=getSelection(),formula=event.target.closest('.math');
 if(selection.rangeCount&&!selection.isCollapsed){
  const range=selection.getRangeAt(0);
  const selectedFormula=formula&&range.intersectsNode(formula);
  const inside=[...range.getClientRects()].some(box=>event.clientX>=box.left&&event.clientX<=box.right&&event.clientY>=box.top&&event.clientY<=box.bottom);
  if(!selectedFormula&&!inside)selection.collapseToStart();
 }
 if(formula)showWholeFormulaSelection(formula,true);
}
function showTableSecondaryMenu(items,event,rail){
 closePopups();
 const menu=$('table-secondary-menu');
 menu.classList.toggle('table-rail-menu',rail);
 menu.replaceChildren(...items.map(item=>{
  if(!item)return document.createElement('hr');
  const button=document.createElement('button');
  button.textContent=item[0];button.tabIndex=-1;button.setAttribute('role','menuitem');
  button.disabled=item[2]===false;
  button.onclick=()=>{hideReadingMenus();item[1]();};
  return button;
 }));
 showContextAt(menu,event.clientX,event.clientY);menu.tablePointer=true;
}
function releaseTableContext(pending,event){
 const hit=tableContextHit(event),target=event.target;
 if(hit?.rail){
  const selection=getSelection();
  if(selection.isCollapsed){const range=document.createRange();range.selectNode(hit.table);selection.removeAllRanges();selection.addRange(range);}
  const {wrap}=hit,extent=wrap.scrollWidth-wrap.clientWidth,page=wrap.clientWidth,offset=wrap.scrollLeft;
  const thumb=page*page/wrap.scrollWidth,click=pending.table.rail&&pending.table.wrap===wrap?pending.table.x:hit.x;
  const here=(click-thumb/2)*extent/(page-thumb);
  const go=(label,x)=>[label,()=>{wrap.scrollLeft=x;}];
  showTableSecondaryMenu([go('滚动至此',here),null,go('左边缘',0),go('右边缘',extent),null,
   go('向左翻页',offset-page),go('向右翻页',offset+page),null,go('向左滚动',offset-16),go('向右滚动',offset+16)],event,true);
 }else if(readingContextTarget(target)){
  const ctx=prepareAnswerContext(event,hit?.table===pending.table.table);
  if(!ctx)return;
  if(ctx.tableObject&&hit)hit.wrap.scrollLeft=hit.wrap.scrollWidth;
  showAnswerMenu(ctx,event.clientX,event.clientY,false,target,true);
 }else if(target===$('composer')){
  const edit=target,selected=edit.selectionStart!==edit.selectionEnd;
  const selection=()=>edit.value.slice(edit.selectionStart,edit.selectionEnd);
  const insert=text=>{edit.setRangeText(text,edit.selectionStart,edit.selectionEnd,'end');edit.dispatchEvent(new Event('input',{bubbles:true}));};
  showTableSecondaryMenu([
   ['剪切',async()=>{await navigator.clipboard.writeText(selection());insert('');},selected],
   ['复制',()=>copy(selection()),selected],
   ['粘贴',async()=>insert(await navigator.clipboard.readText())]
  ],event,false);
 }
}
$('thread').addEventListener('mousedown',event=>{
 if(event.button===0){
  headingPress=null;
  if(!event.ctrlKey&&!event.shiftKey&&!event.altKey&&!event.metaKey&&!event.target.closest('a,button')){
   const heading=event.target.closest('.heading-toggle');
   if(heading){
    event.preventDefault();
    heading.focus({preventScroll:true});
    headingPress=heading;
    return;
   }
  }
 }
 if((event.button!==2&&!(event.button===0&&event.ctrlKey&&!event.shiftKey&&!event.altKey&&!event.metaKey))||!readingContextTarget(event.target))return;
 event.preventDefault();
 const table=tableContextHit(event);
 if(table)prepareTableContext(event,table);
 else if(event.target.closest('.answer .passage,[data-question-citation],.question-text'))focusReadingForContext(event.target);
 pointerReadingContext={target:event.target, button:event.button, table, ctx:table?null:prepareAnswerContext(event), released:false, deferred:null};
});
// Some browsers generate contextmenu on the press; the selection belongs to the
// press, but opening the owned menu belongs to release.
$('thread').addEventListener('contextmenu',event=>{
 if(event.isTrusted&&translatedControlContext===readingContextTarget(event.target)){
  event.preventDefault();event.stopImmediatePropagation();return;
 }
 const pending=pointerReadingContext;
 if(!event.isTrusted||!pending||!readingContextTarget(event.target))return;
 event.preventDefault();
 if(pending.released)return;
 pending.deferred=event;
 event.stopImmediatePropagation();
},true);
document.addEventListener('mouseup',event=>{
 if(event.button===0&&headingPress){
  const heading=headingPress;
  headingPress=null;
  if(heading.isConnected&&document.activeElement===heading&&event.target.closest('.heading-toggle')===heading)toggleHeadingLink(heading);
  return;
 }
 const pending=pointerReadingContext;
 if(!pending||event.button!==pending.button)return;
 pending.released=true;
 if(pending.table){
  translatedControlContext=readingContextTarget(event.target);
  pointerReadingContext=null;
  releaseTableContext(pending,event);
  return;
 }
 if(!readingContextTarget(event.target)||!pending.target.isConnected) {pointerReadingContext=null;return;}
 if(pending.deferred||event.button===0){
  if(event.button===0&&!pending.deferred)translatedControlContext=readingContextTarget(pending.target);
  pending.target.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:event.clientX,clientY:event.clientY}));
 }
 if(pointerReadingContext===pending){setTimeout(()=>{if(pointerReadingContext===pending)pointerReadingContext=null;},0);}
});
$('thread').addEventListener('contextmenu',e=>{
 const staged=pointerReadingContext;
 pointerReadingContext=null;
 const footer=e.target.closest('.turn-footer:not(.folded)');
 if(footer){e.preventDefault();showReplyFooterMenu(footer,e.clientX,e.clientY,Boolean(staged));return;}
 const ctx=staged?.ctx??prepareAnswerContext(e);
 if(!ctx){if(e.target.closest('.branch-origin-view img'))e.preventDefault();return;}
 e.preventDefault();
 showAnswerMenu(ctx,e.clientX,e.clientY,e instanceof ReadingKeyboardContextEvent,e.target,Boolean(staged));
});
$('thread').addEventListener('mousedown',e=>{
 if((e.button===2||e.button===0&&e.ctrlKey)&&e.target.closest('.turn-footer:not(.folded)'))e.preventDefault();
});
$('reader').addEventListener('keydown',event=>{
 if(event.defaultPrevented||event.altKey||event.ctrlKey||event.metaKey||
    !(event.key==='ContextMenu'||event.key==='F10'&&event.shiftKey))return;
 const footer=event.target.closest('.turn-footer:not(.folded)');
 if(footer){event.preventDefault();const rect=footer.getBoundingClientRect();showReplyFooterMenu(footer,rect.left,rect.bottom);return;}
 if(event.target.closest('input,textarea,select,button,[contenteditable]'))return;
 const selection=getSelection(),node=selection?.focusNode;
 if(!node||!$('thread').contains(node))return;
 const target=node.nodeType===Node.ELEMENT_NODE?node:node.parentElement;
 if(!target?.closest('.answer .passage,[data-question-citation],.question-text'))return;
 const anchor=document.createRange();
 anchor.setStart(node,selection.focusOffset);anchor.collapse(true);
 const rect=anchor.getClientRects()[0]||target.getBoundingClientRect();
 const viewport=$('reader').getBoundingClientRect();
 if(rect.bottom<=viewport.top||rect.top>=viewport.bottom||rect.right<viewport.left||rect.left>=viewport.right)return;
 event.preventDefault();
 const region=target.closest('[data-question-citation],.question-text,.answer').getBoundingClientRect();
 target.dispatchEvent(new ReadingKeyboardContextEvent('contextmenu',{bubbles:true,cancelable:true,
  clientX:(region.left+region.right)/2,clientY:(region.top+region.bottom)/2}));
});
$('thread').addEventListener('click',e=>{const b=e.target.closest('[data-bubble]');if(b){const owner=annotationTargets().find(c=>c.id===b.dataset.annotationOwner);if(owner)openEditor(b.dataset.bubble,owner);}});
function annotationTargets(){
 const active=current(),byId=new Map(state.conversations.map(c=>[c.id,c]));
 return [active,...openTabs.filter(id=>id!==active.id).map(id=>byId.get(id)).filter(Boolean)];
}
function chooseAnnotationTarget(target){
 const ctx=context;closePopups();
 if(!annotationTargets().includes(target))return;
 if(ctx?.selected)addAnnotation(ctx,target);else setAnswerMarking(true,target);
}
$('annotate').onclick=()=>chooseAnnotationTarget(current());
$('stop-answer-marking').onclick=()=>{closePopups();setAnswerMarking(false);};
$('thread').addEventListener('pointerup',e=>{
 if(e.button!==0||e.ctrlKey||e.metaKey||e.altKey||e.shiftKey)return;
 if(headingPress)return;
 const image=answerImageAt(e.target);
 if(image&&answerMarking){
  const selection=window.getSelection(),range=document.createRange();
  range.selectNode(image);selection?.removeAllRanges();selection?.addRange(range);
  addAnnotation(targetContext(image));
  return;
 }
 if(e.target.closest('input,textarea,button,a,img'))return;
 showWholeFormulaSelection(e.target,answerMarking);
 if(!answerMarking)return;
 const sel=window.getSelection();
 if(sel?.rangeCount&&!sel.isCollapsed)addAnnotation(targetContext(e.target));
});
$('branch-conversation').onclick=()=>{const ctx=context;closePopups();openBranchFrom(ctx);};
$('copy-selection').onclick=()=>{if(context)copy(context.copyQuote??context.quote);closePopups();};
$('copy-answer').onclick=()=>{if(context)copy(context.paragraph);closePopups();};
const stopReaderAutoScroll=installReaderAutoScroll($('reader'),cancelReadingRestore);
installReaderDragScroll($('reader'));
$('reader').addEventListener('wheel',event=>{
 const inner=event.target.closest('.table-wrap,.equation > .math');
 const horizontal=Math.abs(event.shiftKey&&Math.abs(event.deltaX)<0.01?event.deltaY:event.deltaX);
 const vertical=event.shiftKey?0:Math.abs(event.deltaY);
 if(inner&&inner.scrollWidth>inner.clientWidth&&horizontal>0.01&&horizontal>=vertical)return;
 annotationViewportRefit=null;
 cancelReadingRestore();
},{passive:true});
$('reader').addEventListener('pointerdown',event=>{if(event.isTrusted&&event.button!==1){annotationViewportRefit=null;cancelReadingRestore();}},{passive:true});
// Use the insertion position, so both halves of a glyph agree with keyboard word stops.
let readingSweep;
function readingHit(event){
 const hit=document.caretPositionFromPoint(event.clientX,event.clientY);
 const node=hit?.offsetNode;
 if(node?.nodeType!==Node.TEXT_NODE||!node.length||node.parentElement.closest('a,button,input,textarea,.math,.heading-toggle,[contenteditable=true]'))return;
 const owner=readingSelectionOwner(node);
 if(!owner||!owner.contains(event.target))return;
 return {node,offset:hit.offset,owner,x:event.clientX,y:event.clientY};
}
function placeInlineCaret(formula,after){
 const adjacent=after?formula.nextSibling:formula.previousSibling;
 if(adjacent?.nodeType===Node.TEXT_NODE)getSelection().collapse(adjacent,after?0:adjacent.length);
 else getSelection().collapse(formula.parentNode,Array.prototype.indexOf.call(formula.parentNode.childNodes,formula)+(after?1:0));
}
$('thread').addEventListener('click',event=>{
 if(!event.target.closest('.math'))return;
 event.preventDefault();
 if(event.detail!==1||event.button!==0||answerMarking||
    event.ctrlKey||event.shiftKey||event.altKey||event.metaKey||!getSelection().isCollapsed)return;
 const formula=event.target.closest('.answer p .math[data-display="false"],.question-text p .math[data-display="false"]');
 if(!formula||formula.closest('button,a,[contenteditable=true]'))return;
 const box=formula.getBoundingClientRect();
 placeInlineCaret(formula,event.clientX>box.left+box.width/2);
});
function readingWord(hit){
 if(hit.word)return hit.word;
 const text=hit.node.data,at=Math.min(hit.offset,text.length-1);
 let start=composerWordTarget(text,at,true,true),end=composerWordTarget(text,at,false,false);
 if(readingSweep?.count===2&&hit.node.parentElement.closest('pre')){
  const limit=text.endsWith('\n')?text.length-1:text.length;
  if(text[start]==='\n'){
   while(start>0&&text[start-1]==='\n')start--;
   while(end<limit&&(text[end]==='\n'||text[end]===' '))end++;
  }
  end=end-at>64&&text[end]==='\n'?limit:Math.min(end,limit);
 }
 return hit.word=[start,end];
}
$('reader').addEventListener('mousedown',event=>{
 readingSweep=null;
 if(event.button!==0||event.defaultPrevented||answerMarking||event.ctrlKey||event.shiftKey||event.altKey||event.metaKey)return;
 const paragraph=event.target.closest('.answer p,.question-text p');
 const formula=event.target.closest('.math[data-display="false"]');
 if(event.detail===2&&paragraph&&formula&&!formula.closest('button,a,[contenteditable=true]')){
  event.preventDefault();
  const selection=getSelection(),box=formula.getBoundingClientRect();
  const after=event.clientX>box.left+box.width/2;
  const next=formula.nextSibling;
  if(after&&next?.nodeType===Node.TEXT_NODE&&next.length){
   const [start,end]=readingWord({node:next,offset:0});
   selection.setBaseAndExtent(next,start,next,end);
  }else{
   placeInlineCaret(formula,after);
  }
  return;
 }
 if(event.detail===3&&paragraph?.querySelector('.math')&&!event.target.closest('button,a,input,textarea,[contenteditable=true]')){
  event.preventDefault();
  const range=document.createRange();
  range.selectNodeContents(paragraph);
  const selection=getSelection();
  selection.removeAllRanges();selection.addRange(range);
  return;
 }
 const hit=readingHit(event);
 if(!hit)return;
 // The prototype draws the code padding in CSS, with no character to copy.
 if(event.detail===2&&paragraph){
  const flow=event.target.closest('.code-flow')||hit.node.parentElement.closest('.code-flow');
  const code=flow?.firstElementChild||event.target.closest('code')||hit.node.nextSibling;
  if(code?.matches?.('code')){
   const boxes=(flow||code).getClientRects();
   const box=boxes[0],last=boxes[boxes.length-1];
   const pad=parseFloat(getComputedStyle(code).paddingLeft);
   const next=flow?.nextSibling;
   if(next?.nodeType===Node.TEXT_NODE&&event.clientY>=last.top&&event.clientX>=last.right-pad&&event.clientX<=last.right){
    const spaces=next.data.match(/^[ \t]+/);
    if(spaces){
     event.preventDefault();
     getSelection().setBaseAndExtent(next,0,next,spaces[0].length);
     return;
    }
   }
   const before=event.clientX<box.left&&hit.offset===hit.node.length;
   if(event.clientY<=box.bottom&&(before||event.clientX>=box.left&&event.clientX<box.left+pad/2)){
    event.preventDefault();
    getSelection().collapse(code,0);
    return;
   }
  }
 }
 // End the previous fence selection before Chromium starts dragging it.
 // Otherwise a subsequent triple click can lose its range on mouseup.
 if(event.detail===1&&hit.node.parentElement.closest('pre')&&!getSelection().isCollapsed){
  getSelection().collapse(hit.node,hit.offset);
 }
 readingSweep={origin:hit,count:event.detail,previous:hit};
 if(event.detail<2)return;
 event.preventDefault();
 const selection=getSelection();
 if(event.detail===3){
  const block=hit.node.parentElement.closest('p,li,pre,blockquote')||hit.node.parentElement;
  const nodes=sourceTextNodes(block);
  if(nodes.length){
   const last=nodes.at(-1);
   const trailing=block.matches('pre')&&last.data.endsWith('\n')?1:0;
   selection.setBaseAndExtent(nodes[0],0,last,last.length-trailing);
  }
 }else{
  const [start,end]=readingWord(hit);
  // A style boundary can split the trailing space from the word.
  let tail=hit.node,limit=end;
  if(end===hit.node.length&&paragraph&&!hit.node.parentElement.closest('code')){
   let run=hit.node;
   while(run!==paragraph&&!run.nextSibling)run=run.parentNode;
   const next=run!==paragraph?run.nextSibling:null;
   const spaces=next?.nodeType===Node.TEXT_NODE&&next.data.match(/^[ \t]+/);
   if(spaces){tail=next;limit=spaces[0].length;}
  }
  selection.setBaseAndExtent(hit.node,start,tail,limit);
 }
});
function extendReadingSweep(event){
 const sweep=readingSweep;
 if(!sweep||sweep.count===3)return;
 const origin=sweep.origin;
 if(sweep.previous===origin&&event.clientX===origin.x&&event.clientY===origin.y)return;
 const hit=readingHit(event);
 if(!hit||hit.owner!==origin.owner)return;
 const {node,offset}=origin;
 const before=(a,b)=>a.node===b.node?a.offset<b.offset:!!(a.node.compareDocumentPosition(b.node)&Node.DOCUMENT_POSITION_FOLLOWING);
 const backward=before(hit,origin);
 const previous=sweep.previous;
 sweep.previous=hit;
 const [start,end]=readingWord(origin);
 if(sweep.count===1&&node===hit.node&&hit.offset>=start&&hit.offset<=end)return;
 if(previous.node===hit.node&&previous.offset===hit.offset)hit.word=previous.word;
 const [left,right]=readingWord(hit);
 const selection=getSelection();
 if(sweep.count===2){
  if(node===hit.node&&start===left)selection.setBaseAndExtent(node,start,node,end);
  else selection.setBaseAndExtent(node,backward?end:start,hit.node,backward?left:right);
  return;
 }
 const acrossGap=!backward&&node!==hit.node&&previous.node===hit.node&&previous.offset===0&&hit.x<origin.x;
 if(acrossGap||(backward?before(previous,hit):before(hit,previous)))sweep.partial={node:hit.node,left};
 const exact=hit.offset===left||sweep.partial?.node===hit.node&&sweep.partial.left===left;
 const anchor=backward?(offset===start?offset:end):start;
 selection.setBaseAndExtent(node,anchor,hit.node,exact?hit.offset:backward?left:right);
}
$('reader').addEventListener('mousemove',event=>{
 if(!(event.buttons&1))readingSweep=null;
 else if(readingSweep)extendReadingSweep(event);
});
document.addEventListener('mouseup',event=>{
 if(event.button!==0)return;
 if(readingSweep)extendReadingSweep(event);
 readingSweep=null;
});

function extendFenceKey(selection,forward,horizontal,control){
 const node=selection.focusNode,offset=selection.focusOffset;
 if(node.nodeType!==Node.TEXT_NODE)return false;
 if(!horizontal&&!control)return false;
 const fence=node.parentElement.closest('pre');
 if(horizontal&&!fence)return false;
 const end=n=>n.length-(n.parentElement.closest('pre')&&n.data.endsWith('\n')?1:0);
 const limit=end(node);
 // Look up the adjacent passage only when moving across the boundary.
 if(!horizontal||(forward?offset>=limit:!offset)){
  if(!horizontal&&!forward&&offset){
   if(!fence)return false;
   selection.extend(node,0);
   return true;
  }
  const passage=node.parentElement.closest('.passage');
  const adjacent=forward?passage?.nextElementSibling:passage?.previousElementSibling;
  const next=adjacent?.querySelector(':scope > .passage-body > :is(p,pre)');
  if(!next||!fence&&!next.matches('pre'))return false;
  const previousEnd=horizontal&&!forward;
  const target=sourceTextNodes(next).at(previousEnd?-1:0);
  if(!target)return false;
  selection.extend(target,previousEnd?end(target):0);
  return true;
 }
 if(control){
  let to=composerWordTarget(node.data,offset,!forward,false);
  if(forward&&node.data[offset]==='\n'){
   while(to<limit&&/[ \n]/.test(node.data[to]))to++;
  }else if(!forward&&node.data[to]==='\n'){
   while(to>0&&node.data[to-1]==='\n')to--;
  }
  selection.extend(node,Math.min(to,limit));
  return true;
 }
 return false;
}
// A collapsed DOM range on an empty code line has no client rect.
function readingCaretRect(selection){
 const r=selection.getRangeAt(0),box=r.getBoundingClientRect();
 if(box.height||r.startContainer.nodeType!==Node.TEXT_NODE||r.startContainer.data[r.startOffset]!=='\n')return box;
 const line=r.cloneRange();
 line.setEnd(r.startContainer,r.startOffset+1);
 return line.getBoundingClientRect();
}
// The same DOM offset can be the end of one displayed line or the
// start of the next. Retain the selected side when crossing a wrap.
function fenceTrailingColumn(node,offset,anchor,start){
 if(!offset||offset>=node.length)return null;
 const range=document.createRange();
 range.setStart(node,offset-1);
 range.setEnd(node,offset);
 const last=range.getBoundingClientRect();
 if(node.data[offset-1]==='\n'){
  const width=parseFloat(getComputedStyle(node.parentElement.closest('pre')).fontSize)/2;
  return {node,offset,anchor,start,visual:node,index:offset-1,x:last.left+width};
 }
 range.setStart(node,offset);
 range.setEnd(node,offset+1);
 return range.getBoundingClientRect().top>last.top+1
  ?{node,offset,anchor,start,visual:node,index:offset-1,x:last.right}:null;
}
let readingColumn=null;
$('reader').addEventListener('pointerdown',()=>{readingColumn=null;});
$('reader').addEventListener('keydown',e=>{
 const area=e.currentTarget;
 const vertical=e.shiftKey&&!e.ctrlKey&&!e.metaKey&&!e.altKey&&['ArrowDown','ArrowUp'].includes(e.key);
 const previousColumn=readingColumn;
 if(!vertical&&e.key!=='Shift')readingColumn=null;
 if(e.defaultPrevented||e.altKey||e.isComposing)return;
 if((e.ctrlKey||e.metaKey)&&!e.shiftKey&&e.key.toLowerCase()==='a'){
  if(e.target===area){e.preventDefault();return;}
  if(!e.target.matches('.answer,.question'))return;
  const owner=e.target.matches('.answer')?e.target:e.target.querySelector('.question-text');
  if(!owner)return;
  e.preventDefault();
  const selection=getSelection();
  if(selection.anchorNode===owner&&selection.anchorOffset===0&&
     selection.focusNode===owner&&selection.focusOffset===owner.childNodes.length)return;
  const range=document.createRange();
  range.selectNodeContents(owner);
  selection.removeAllRanges();selection.addRange(range);
  return;
 }
 if(e.metaKey||e.target!==area&&!e.target.matches('.answer,.question'))return;
 const edge=e.key==='Home'||e.key==='End';
 const textArrow=e.target!==area&&['ArrowLeft','ArrowRight','ArrowUp','ArrowDown'].includes(e.key);
 const textEdge=e.target!==area&&e.shiftKey&&(edge||e.key==='PageUp'||e.key==='PageDown');
 if(!textArrow&&!textEdge&&(e.ctrlKey&&!edge||e.shiftKey&&e.key!==' '))return;
 if(textEdge&&!edge&&e.ctrlKey){e.preventDefault();return;}
 const horizontal=e.key==='ArrowLeft'||e.key==='ArrowRight';
 if(horizontal&&e.target===area)return;
 if(!edge&&!horizontal&&!['ArrowUp','ArrowDown','PageUp','PageDown',' '].includes(e.key))return;
 e.preventDefault();
 annotationViewportRefit=null;
 cancelReadingRestore();
 // Navigation reveals the active endpoint even when the selection is empty.
 if(e.key===' ')return;
 if(e.target!==area){
  const selection=getSelection();
  if(!selection.rangeCount||!e.target.contains(selection.focusNode))return;
  if(textEdge){
   const owner=e.target.matches('.answer')?e.target:e.target.querySelector('.question-text');
   if(!owner||!owner.contains(selection.focusNode)||!owner.contains(selection.anchorNode))return;
   const end=e.key==='End'||e.key==='PageDown';
   const anchor=selection.anchorNode,start=selection.anchorOffset;
   const node=selection.focusNode,offset=selection.focusOffset;
   if(edge&&!e.ctrlKey){
    const fence=node.nodeType===Node.TEXT_NODE&&node.parentElement.closest('pre');
    const prior=fence&&previousColumn?.node===node&&previousColumn.offset===offset&&
     previousColumn.anchor===anchor&&previousColumn.start===start&&!selection.isCollapsed?previousColumn:null;
    if(end&&prior){
     readingColumn=prior;
     return;
    }
    selection.collapse(node,prior?.index??offset);
    let atStart=false;
    if(end&&fence){
     selection.modify('move','backward','lineboundary');
     atStart=selection.focusNode===node&&selection.focusOffset===offset;
     selection.collapse(node,offset);
    }
    selection.modify('move',end?'forward':'backward','lineboundary');
    if(end&&fence&&selection.focusNode===node){
     const to=selection.focusOffset;
     if(atStart&&node.data[to]==='\n'&&to+1<node.length)selection.collapse(node,to+1);
     if(selection.focusOffset>offset)readingColumn=fenceTrailingColumn(node,selection.focusOffset,anchor,start);
    }
    const line=selection.getRangeAt(0);
    if(!owner.contains(selection.focusNode)||end&&line.comparePoint(anchor,start)>0)
     selection.setBaseAndExtent(anchor,start,node,offset);
    else selection.setBaseAndExtent(anchor,start,selection.focusNode,selection.focusOffset);
   }else{
    const walker=document.createTreeWalker(owner,NodeFilter.SHOW_TEXT);
    let target;
    if(end){
     walker.currentNode=owner.lastChild||owner;
     while(walker.currentNode.lastChild)walker.currentNode=walker.currentNode.lastChild;
     target=walker.currentNode.nodeType===Node.TEXT_NODE?walker.currentNode:walker.previousNode();
    }else target=walker.nextNode();
    const boundary=target;
    while(target&&(!target.data.trim()||target.parentElement.closest('.margin-notes,.same-turn-link')))
     target=end?walker.previousNode():walker.nextNode();
    if(!target)return;
    const caret=document.createRange();
    caret.setStart(node,offset);caret.collapse(true);
    const source=caret.getBoundingClientRect();
    caret.setStart(target,end?target.length:0);caret.collapse(true);
    let box=caret.getBoundingClientRect();
    if(end&&(edge||Math.abs(source.top-box.top)<=1)&&!boundary.data.trim()){
     selection.extend(boundary,boundary.length);
     const clip=area.getBoundingClientRect();
     if(box.bottom>clip.bottom)area.scrollTop+=box.bottom-clip.bottom;
     else if(box.top<clip.top)area.scrollTop+=box.top-clip.top;
     return;
    }
    selection.extend(target,end?target.length:0);
    if(!edge&&Math.abs(source.top-box.top)>1){
     const clip=area.getBoundingClientRect();
     if(box.top<clip.top)area.scrollTop+=box.top-clip.top;
     else if(box.bottom>clip.bottom)area.scrollTop+=box.bottom-clip.bottom;
     box=caret.getBoundingClientRect();
     const hit=document.caretPositionFromPoint(source.left,box.top+box.height/2);
     if(hit&&owner.contains(hit.offsetNode))selection.extend(hit.offsetNode,hit.offset);
    }
   }
  }
  if(textArrow&&e.shiftKey){
   const forward=e.key==='ArrowRight'||e.key==='ArrowDown';
   const node=selection.focusNode,offset=selection.focusOffset;
   const neighbor=horizontal&&node.nodeType===Node.TEXT_NODE&&
    (forward?offset===node.length&&node.nextSibling:offset===0&&node.previousSibling);
   if(extendFenceKey(selection,forward,horizontal,e.ctrlKey)){
    readingColumn=null;
   }else if(neighbor?.matches?.('.math')){
    const after=forward?neighbor.nextSibling:neighbor.previousSibling;
    if(after?.nodeType===Node.TEXT_NODE)selection.extend(after,forward?0:after.length);
    else selection.extend(neighbor.parentNode,Array.prototype.indexOf.call(neighbor.parentNode.childNodes,neighbor)+(forward?1:0));
   }else if(horizontal&&e.ctrlKey&&node.nodeType===Node.TEXT_NODE&&(forward?offset<node.length:offset>0)){
    selection.extend(node,composerWordTarget(node.data,offset,!forward,false));
   }else{
    const unit=horizontal?'character':e.ctrlKey?'paragraphboundary':'line';
    const anchor=selection.anchorNode,start=selection.anchorOffset;
    const prior=vertical&&readingColumn?.node===node&&readingColumn.offset===offset?readingColumn:null;
    if(prior)selection.collapse(prior.visual,prior.index);
    else selection.collapse(node,offset);
    const x=vertical?(prior?.x??readingCaretRect(selection).left):0;
    selection.modify('move',forward?'forward':'backward',unit);
    if(horizontal&&forward&&!e.ctrlKey&&node.nodeType===Node.TEXT_NODE&&selection.focusNode===node&&
       node.parentElement.closest('pre'))readingColumn=fenceTrailingColumn(node,selection.focusOffset,anchor,start);
    if(vertical&&e.target.contains(selection.focusNode)){
     const rect=readingCaretRect(selection);
     const hit=document.caretPositionFromPoint(x,rect.top+rect.height/2);
     if(hit&&e.target.contains(hit.offsetNode))selection.collapse(hit.offsetNode,hit.offset);
     const visual=selection.focusNode,index=selection.focusOffset;
     if(forward&&visual.nodeType===Node.TEXT_NODE&&visual.parentElement.closest('pre')&&
        visual.data[index]==='\n'&&readingCaretRect(selection).left+1<x){
      // Retain the visual row when selecting a break past the end of a short line.
      if(index+1<visual.length)selection.collapse(visual,index+1);
      else{
       const next=visual.parentElement.closest('.passage')?.nextElementSibling;
       const first=next&&sourceTextNodes(next)[0];
       if(first&&e.target.contains(first))selection.collapse(first,0);
      }
     }else if(forward&&visual.nodeType===Node.TEXT_NODE&&index===visual.length&&!visual.nextSibling&&
        selection.getRangeAt(0).getBoundingClientRect().left+1<x){
      selection.modify('move','forward','character');
     }
     readingColumn={node:selection.focusNode,offset:selection.focusOffset,visual,index,x};
    }
    if(unit==='paragraphboundary'){
     if(forward)selection.modify('move','forward','character');
     else if(selection.focusNode===node&&selection.focusOffset===offset){
      selection.modify('move','backward','character');
      selection.modify('move','backward','paragraphboundary');
     }
    }
    if(e.target.contains(selection.focusNode))selection.setBaseAndExtent(anchor,start,selection.focusNode,selection.focusOffset);
    else selection.setBaseAndExtent(anchor,start,node,offset);
   }
  }
  const caret=document.createRange();
  caret.setStart(selection.focusNode,selection.focusOffset);caret.collapse(true);
  const box=selection.focusNode===e.target?e.target.getBoundingClientRect():caret.getBoundingClientRect();
  const clip=area.getBoundingClientRect();
  if(box.bottom>clip.bottom)area.scrollTop+=box.bottom-clip.bottom;
  else if(box.top<clip.top&&selection.focusNode!==e.target)area.scrollTop+=box.top-clip.top;
  return;
 }
 if(edge){
  if(e.ctrlKey)area.scrollTop=e.key==='Home'?0:area.scrollHeight;
  return;
 }
 const step=e.key.startsWith('Page')?area.clientHeight:16;
 area.scrollTop+=e.key.endsWith('Down')?step:-step;
});
$('reader').onscroll=()=>{
 const offset=$('reader').scrollTop;
 const correction=chromeScrollOffset;chromeScrollOffset=null;
 if(correction===offset){if(annotationViewportRefit)recordAnnotationReadingGeometry();return;}
 // A click may scroll before opening the editor and receive the scroll event afterward.
 if(annotationViewportResized()||annotationViewportRefit){recordAnnotationReadingGeometry();positionEditor();}
 else if(offset!==annotationReadingOffset)commitAnnotation();
 const menu=document.querySelector('.reading-command-menu:not([hidden])');
 if(menu&&!menu.routesKeysThroughSource&&menu.readingOffset!==offset)hideReadingMenus();
 if(!restoring){clearTimeout(scrollTimer);scrollTimer=setTimeout(saveReading,700);}
};
window.addEventListener('pagehide',saveReading);
const composerOnMac=/Mac|iPhone|iPad/i.test(navigator.userAgentData?.platform||navigator.platform);
// Padding takes focus without changing the existing selection or scroll offset.
function composerPointerZone(field,event){
 const box=field.getBoundingClientRect(), x=event.clientX-box.left, y=event.clientY-box.top;
 const rail=field.scrollHeight>field.clientHeight?14:0;
 if(rail&&x>=box.width-rail)return 'rail';
 return y<12||y>=box.height-9||x>box.width-rail-14?'padding':'text';
}
$('composer').addEventListener('pointermove',function(event){
 this.style.cursor=composerPointerZone(this,event)==='text'?'text':'default';
});
$('composer').addEventListener('mousedown',function(event){
 if(event.button!==0||composerPointerZone(this,event)!=='padding')return;
 event.preventDefault();
 const top=this.scrollTop;
 this.focus({preventScroll:true});
 this.scrollTop=top;
});
$('composer').oninput=()=>{current().draft=$('composer').value;updateComposerAction();persist();};
const composerGraphemes=new Intl.Segmenter(undefined,{granularity:'grapheme'});
function composerWordTarget(text,offset,backward,includeCurrent){
 const graphemes=composerGraphemes.segment(text);
 function kind(i){
  const c=text[i];
  if(c==='\t')return 'tab';
  if(/[\r\n\u2028\u2029]/u.test(c))return 'newline';
  if(/\s/u.test(c))return 'space';
  if(/[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]/u.test(c))return 'han';
  if(/[\u3041-\u309f]/u.test(c))return 'hiragana';
  if(/[\u30a0-\u30ff\uff66-\uff9f]/u.test(c))return 'katakana';
  if((c==="'"||c==='’')&&i>0&&i+1<text.length&&/[\p{L}\p{N}]/u.test(text[i-1])&&/[\p{L}\p{N}]/u.test(text[i+1]))return 'text';
  return /[\p{P}\p{S}]/u.test(c)?'punctuation':'text';
 }
 function boundary(i){
  if(i===0||i===text.length)return true;
  const right=kind(i);
  if(right==='space')return false;
  if(right==='newline'||right==='han')return true;
  return kind(text.charCodeAt(i-1)<128?i-1:graphemes.containing(i-1).index)!==right;
 }
 if(includeCurrent&&boundary(offset))return offset;
 do{
  const index=backward?offset-1:offset;
  if(index<0||index>=text.length)return offset;
  // Adjacent ASCII characters have no combining marks or surrogate pairs.
  if(text.charCodeAt(index)<128&&text.charCodeAt(index+1)<128){
   offset+=backward?-1:1;
  }else{
   const current=graphemes.containing(index);
   offset=current.index+(backward?0:current.segment.length);
  }
 }while(!boundary(offset));
 return offset;
}
function revealComposerWord(field,target){
 if(field.scrollHeight<=field.clientHeight)return;
 const style=getComputedStyle(field),line=parseFloat(style.lineHeight),padding=parseFloat(style.paddingTop);
 const height=field.clientHeight-padding-parseFloat(style.paddingBottom);
 // The last displayed line is already known from the scroll extent.
 if(target===field.value.length){field.scrollTop=field.scrollHeight;return;}
 const text=field.value,box=field.closest('.code-editor');
 let index=0,start=0;
 for(let end=text.indexOf('\n');end>=0&&end<target;end=text.indexOf('\n',start)){
  index++;start=end+1;
 }
 const number=box.querySelector('.line-numbers>div').children[index];
 if(!number)return;
 let row=number.offsetTop;
 if(number.offsetHeight>line&&target>start){
  // Reuse the gutter's logical row. Only the wrapped line containing the caret needs measuring.
  const measure=document.createElement('div'),end=text.indexOf('\n',start);
  measure.className='editor-measure';
  Object.assign(measure.style,{font:style.font,lineHeight:style.lineHeight,tabSize:style.tabSize,
   width:(field.clientWidth-parseFloat(style.paddingLeft)-parseFloat(style.paddingRight))+'px'});
  measure.textContent=text.slice(start,end<0?text.length:end);
  box.append(measure);
  const range=document.createRange(),offset=Math.min(target-start,measure.textContent.length-1);
  range.setStart(measure.firstChild,offset);
  range.setEnd(measure.firstChild,offset+1);
  row+=line*Math.floor((range.getBoundingClientRect().top-measure.getBoundingClientRect().top)/line);
  measure.remove();
 }
 const top=row+29/30,bottom=top+18.75,margin=height/4;
 let y=field.scrollTop;
 if(bottom+padding>y+height)y=bottom+padding+margin-height;
 else if(top+padding<y)y=row+line-18.75+padding-margin;
 if(height<line*2)y=Math.min(top,Math.max(y,bottom-height));
 field.scrollTop=y;
}
function composerWordKey(field,event){
 const {key,shiftKey:extend}=event;
 const deleting=!extend&&(key==='Backspace'||key==='Delete');
 if(!deleting&&key!=='ArrowLeft'&&key!=='ArrowRight')return false;
 event.preventDefault();
 const backward=key==='ArrowLeft'||key==='Backspace';
 const start=field.selectionStart,end=field.selectionEnd;
 const reversed=field.selectionDirection==='backward';
 const anchor=reversed?end:start;
 const active=extend?(reversed?start:end):(backward?start:end);
 const target=deleting&&start!==end?active:composerWordTarget(field.value,active,backward,!extend&&start!==end);
 if(deleting){
  if(field.readOnly||field.disabled||start===end&&active===target)return true;
  if(start===end)field.setSelectionRange(Math.min(active,target),Math.max(active,target));
  document.execCommand('delete');
 }else{
  if(extend)field.setSelectionRange(Math.min(anchor,target),Math.max(anchor,target),target<anchor?'backward':'forward');
  else field.setSelectionRange(target,target);
  revealComposerWord(field,target);
 }
 return true;
}
$('composer').onkeydown=e=>{
 if(!e.isComposing&&!e.altKey&&!e.metaKey&&!e.defaultPrevented){
  const field=e.currentTarget;
  if(e.ctrlKey&&composerWordKey(field,e))return;
  if(e.ctrlKey&&!e.shiftKey){
   const key=e.key.toLowerCase();
   if(key==='a'){
    e.preventDefault();
    const top=field.scrollTop;
    field.select();
    field.scrollTop=top;
    return;
   }
   if(key==='z'||key==='y'){
    e.preventDefault();
    document.execCommand(key==='z'?'undo':'redo');
    return;
   }
  }
  if(composerOnMac&&!e.ctrlKey&&(e.key==='PageUp'||e.key==='PageDown')){
   const selection=window.getSelection();
   if(selection?.modify){
    e.preventDefault();
    const style=getComputedStyle(field),line=parseFloat(style.lineHeight);
    const height=field.clientHeight-parseFloat(style.paddingTop)-parseFloat(style.paddingBottom);
    const rows=Math.max(1,Math.floor(height/line)),top=field.scrollTop;
    const down=e.key==='PageDown';
    for(let i=0;i<rows;i++)selection.modify(e.shiftKey?'extend':'move',down?'forward':'backward','line');
    const inset=height>rows*line&&down&&top===0?Math.min(29/30,height-rows*line):0;
    field.scrollTop=top+(down?1:-1)*rows*line+inset;
    return;
   }
  }
  const verticalBoundary=e.ctrlKey&&(e.key==='ArrowUp'||e.key==='ArrowDown');
  if(verticalBoundary||(composerOnMac&&(e.key==='Home'||e.key==='End'))){
   // Use the browser's displayed lines so soft wraps and composed characters stay intact.
   const selection=window.getSelection();
   if(selection?.modify){
    e.preventDefault();
    const end=e.key==='End'||e.key==='ArrowDown',top=field.scrollTop;
    if(e.shiftKey&&(e.ctrlKey||field.selectionStart!==field.selectionEnd)){
     const backward=field.selectionDirection==='backward';
     const anchor=backward?field.selectionEnd:field.selectionStart;
     const active=backward?field.selectionStart:field.selectionEnd;
     let target=end?field.value.length:0;
     if(!e.ctrlKey){
      field.setSelectionRange(active,active);
      selection.modify('move',end?'forward':'backward','lineboundary');
      target=field.selectionStart;
      // Windows keeps a backward selection intact when End cannot reach the anchor.
      if(end&&target<anchor)target=active;
     }
     field.setSelectionRange(Math.min(anchor,target),Math.max(anchor,target),target<anchor?'backward':'forward');
    }else if(e.ctrlKey){
     const target=end?field.value.length:0;
     if(field.selectionStart!==target||field.selectionEnd!==target)field.setSelectionRange(target,target);
    }else selection.modify(e.shiftKey?'extend':'move',end?'forward':'backward','lineboundary');
    if(e.ctrlKey){
     // Match the 18.75 px Sarasa caret within its 20 px line.
     const bottom=field.scrollHeight-field.clientHeight;
     field.scrollTop=end?Math.max(top,bottom-(e.shiftKey||field.value.endsWith('\n')?0:17/60)):Math.min(top,29/30);
    }
    return;
   }
  }
 }
 const sendModifier=e.ctrlKey||(composerOnMac&&e.metaKey);
 if(e.key==='Enter'&&sendModifier&&!e.shiftKey&&!e.altKey&&!e.isComposing){
  e.preventDefault();e.stopPropagation();if(!e.repeat)send();
 }
};
$('send').onclick=()=>send();$('stop').onclick=()=>{
 if(running){stopConversation();return;}
 const waiting=composerWaitingTurn();
 if(waiting)turnDecision.end(waiting);
};
$('composer-steer').onclick=()=>submitComposerFollowUp('steer');
$('composer-enqueue').onclick=()=>submitComposerFollowUp('queue');
$('resume-composer-queue').onclick=resumeComposerQueue;
function composerOption(op){
 if(['upload','reference','directory'].includes(op)){choosePrototypeAttachment(op);return;}
 if(op==='add'){
  const c=current();
  c.entries.push({id:crypto.randomUUID(),number:c.next++,title:'问题',question:'',selected:true,state:'待提交',sources:[],pdf:[],quote:''});
  renderEntries();record('add-entry');$('composer').focus({preventScroll:true});
 }
 if(op==='all'){
  current().entries.forEach(e=>e.selected=true);
  for(const entry of current().prototypeAttachments||[])entry.selected=true;
  renderEntries();record('select-all');
 }
 if(op==='clear'){
  current().entries=current().entries.filter(e=>e.state!=='已完成'||protectedAnnotation(e));
  renderEntries();record('clear-done');
 }
 if(op==='settings')showSettings();
 if(op==='refresh'&&!running)status('原型未连接账号；可用演示模型：GPT-6.1-Sol。');
}
composerOptions=new ComposerOptionsPopup($('options-button'),$('options'),()=>{
 hideReadingMenus(false);
 composerChoices?.close();
},composerOption);
$('permission').onchange=()=>{current().permission=$('permission').value;record('permission',{value:current().permission});};
function setModelPreference(field){
 const c=current(),previous={model:c.model,effort:c.effort,modelPreferenceExplicit:c.modelPreferenceExplicit};
 const selected=$(field).value;
 const model=field==='model'?selected:conversationModel(c);
 if(!prototypeModels(catalogProvider).some(([id])=>id===model)) {renderComposerModelChoices();return;}
 if(field==='model') c.effort=prototypeComposerModels.effortAfterModelChange(model,conversationEffort(c));
 else if(!prototypeComposerModels.effortOptions(model).some(([value])=>value===selected)) {renderComposerModelChoices();return;}
 c[field]=selected;c.modelPreferenceExplicit=true;
 if(!persist()){Object.assign(c,previous);renderComposerModelChoices();return;}
 renderComposerModelChoices();
 record(field,{value:c[field]});
}
$('model').onchange=()=>setModelPreference('model');
$('effort').onchange=()=>setModelPreference('effort');
composerChoices=new ComposerChoicesPopup([$('permission'),$('model'),$('effort')],()=>closePopups(true));

function prototypeModels(provider) {
 if(provider === 'agy') return [['agy-demo-model','Antigravity 演示模型']];
 return provider === 'magpie' ? [['codex/gpt-6.1-sol','codex/gpt-6.1-sol']] :
   provider ? [['gpt-6.1-sol','GPT-6.1-Sol'],['example-model-b','示例模型 B']] : [];
}
function syncPrototypeModelCatalog(profile) {
 catalogProvider=profile?.type || '';
 if(profile) {
  const available=prototypeModels(catalogProvider);
  state.defaultModel=available.some(([id])=>id===profile.model)?profile.model:available[0]?.[0]||profile.model;
  state.defaultEffort=prototypeComposerModels.effortAfterModelChange(state.defaultModel,profile.effort);
 }
 renderComposerModelChoices();
 prototypeComposerModels.setOptions($('settings-model'),prototypeModels(catalogProvider),defaultModel());
}
const connections = setupConnectionSettings(KEY, $('composer-workspace'), syncPrototypeModelCatalog, {model:defaultModel(),effort:defaultEffort()});

const composerShell=$('composer').closest('.composer-shell');
const composerToolbar=composerShell.querySelector('.composer-toolbar');
function sizeComposerToolbar(){
 const width=composerShell.getBoundingClientRect().width;
 if(!width)return;
 composerToolbar.toggleAttribute('data-narrow-model',width<420);
 const permission=$('permission').getBoundingClientRect().width;
 const model=$('model').getBoundingClientRect().width,effort=$('effort').getBoundingClientRect().width;
 const connection=$('composer-workspace'),limit=Math.min(118,Math.max(0,width-model-effort-114));
 const labelWidth=Math.min(limit,connection.scrollWidth),newLimit=limit+'px';
 if(connection.style.maxWidth!==newLimit)connection.style.maxWidth=newLimit;
 composerToolbar.toggleAttribute('data-compact',width<permission+model+effort+labelWidth+175);
}
const composerToolbarSize=new ResizeObserver(sizeComposerToolbar);
for(const element of [composerShell,$('permission'),$('model'),$('effort'),$('composer-workspace')])composerToolbarSize.observe(element);
const composerToolbarContent=new MutationObserver(sizeComposerToolbar);
composerToolbarContent.observe($('composer-workspace'),{childList:true,subtree:true,characterData:true});
const findField=$('search-input');
let findOffset=0;
findField.oninput=search;
findField.addEventListener('keydown',event=>{
 if(event.isComposing||!event.ctrlKey||event.metaKey||event.altKey||event.shiftKey||event.key.toLowerCase()!=='a')return;
 event.preventDefault();
 const offset=findField.scrollLeft;
 findField.select();
 findField.scrollLeft=offset;
});
findField.addEventListener('blur',()=>{
 const value=findField.value;
 findOffset=findField.scrollLeft;
 // Chromium resets a single-line input to the start after the blur handler.
 requestAnimationFrame(()=>{
  if(document.activeElement!==findField&&findField.value===value)findField.scrollLeft=findOffset;
 });
});
findField.addEventListener('paste',event=>{
 const text=event.clipboardData?.getData('text/plain');
 if(!text||!/[\r\n]/.test(text))return;
 event.preventDefault();
 findField.setRangeText(text.split(/[\r\n]/,1)[0],findField.selectionStart,findField.selectionEnd,'select');
 search();
});
$('search-prev').onclick=()=>{if(matches.length){matchIndex--;showMatch();}};
$('search-next').onclick=()=>{if(matches.length){matchIndex++;showMatch();}};
const composerTabOrder=['composer','composer-steer','composer-enqueue','options-button','permission','entries-button',
 'attachments-button','model','effort','send','stop','branch-relations','branch-upstream','branch-downstream','bookmark-ball'];
function advanceComposerFocus(event){
 if(event.defaultPrevented||event.key!=='Tab'||event.altKey||event.ctrlKey||event.metaKey||event.isComposing)return;
 const source=event.target.id;
 if(source==='composer')return;
 if(!$('search').hidden && $('bookmark-panel').hidden &&
    ((source==='bookmark-ball'&&!event.shiftKey)||(source==='search-next'&&event.shiftKey))){
  event.preventDefault();$(event.shiftKey?'bookmark-ball':'search-next').focus({preventScroll:true});return;
 }
 if(source==='bookmark-ball'&&!event.shiftKey){
  event.preventDefault();($('bookmark-panel').hidden?$('reader'):$('bookmark-search')).focus();return;
 }
 if(source==='reader'&&!current().turns.length&&!current().branchSource&&!running){
  event.preventDefault();$(event.shiftKey?'bookmark-ball':'composer').focus({preventScroll:true});return;
 }
 const stops=composerTabOrder.map($).filter(control=>control.getClientRects().length&&!control.disabled);
 const index=stops.indexOf(event.target);
 if(index<0)return;
 const target=stops[index+(event.shiftKey?-1:1)];
 if(!target)return;
 event.preventDefault();target.focus({preventScroll:true});
}
const historyDialog=createHistoryManager({getConversations:()=>state.conversations,getActive:()=>state.active,isOpen:id=>openTabs.includes(id),
 rename:(id,title)=>{const c=state.conversations.find(c=>c.id===id);if(c)c.title=title;renderTabs();record('rename-conversation',{id,title});},
 remove:ids=>{if(ids.some(id=>openTabs.includes(id)))throw new Error('会话窗口已打开，关闭后才能删除。');state.conversations=state.conversations.filter(c=>!ids.includes(c.id));if(!state.conversations.length){const c={id:crypto.randomUUID(),title:'新对话',turns:[],entries:[],next:1,draft:''};state.conversations.push(c);}if(ids.includes(state.active))state.active=state.conversations[0].id;record('delete-conversations',{ids});},
 open:id=>{openConversation(id);document.querySelector('main.app').focus({preventScroll:true});}
});
$('reopen').onclick=showChat;
document.addEventListener('pointerdown',e=>{if(!e.target.closest('#ai-menu,#ai-history-menu,#ai-menu-button'))hideAiMenu();});
let dismissedMenuButton;
document.addEventListener('pointerdown',e=>{
 pointerReadingContext=null;translatedControlContext=undefined;dismissedMenuButton=null;
 if(!e.target.closest('.reading-command-menu')&&hideReadingMenus(false)&&e.button===0){
  const button=e.target.closest('button:enabled,[role="button"]:not([aria-disabled="true"])');
  if(button&&!button.closest('#reader')){dismissedMenuButton=button;e.preventDefault();button.focus({preventScroll:true});}
 }
 if(answerMarking&&!e.target.closest('#reader,.reading-command-menu,#annotation-editor'))setAnswerMarking(false);
});
document.addEventListener('click',e=>{
 const button=dismissedMenuButton;dismissedMenuButton=null;
 if(button?.contains(e.target)){e.preventDefault();e.stopImmediatePropagation();}
},true);
for(const menu of document.querySelectorAll('.reading-command-menu')){
 for(const button of menu.querySelectorAll('button')){
  button.tabIndex=-1;button.setAttribute('role','menuitem');
  if(button.dataset.gesture)button.setAttribute('aria-label',button.textContent);
 }
 menu.addEventListener('mousedown',e=>e.preventDefault());
 menu.addEventListener('pointermove',e=>{
  if(!menu.tablePointer&&!menu.matches('#answer-menu,#question-citation-menu,#reply-footer-menu,#composer-edit-menu'))return;
  const row=e.target.closest('button:enabled');
  if(row&&document.activeElement!==row){
   if(menu.routesKeysThroughSource){
    menu.routesKeysThroughSource=false;
    menu.returnFocus=document.activeElement;
    menu.readingOffset=$('reader').scrollTop;
   }
   row.focus({preventScroll:true});
  }
 });
}
document.addEventListener('keydown',e=>{
 const menu=document.querySelector('.reading-command-menu:not([hidden])');
 if(!menu)return;
 const child=menu.querySelector('.annotation-target-children:not([hidden])');
 const parent=menu.querySelector('[aria-haspopup="menu"][data-annotation-target]');
 const scope=child?.contains(document.activeElement)?child:menu;
 const rows=[...scope.querySelectorAll('button:not([hidden]):enabled')].filter(row=>row.getClientRects().length&&
  (!parent||scope===child||!child?.contains(row))),index=rows.indexOf(document.activeElement);
 if(menu.routesKeysThroughSource&&index<0)return;
 const handled=()=>{e.preventDefault();e.stopImmediatePropagation();};
 if(child&&(e.key==='Escape'||e.key==='ArrowLeft')){
  handled();child.hidden=true;parent.setAttribute('aria-expanded','false');parent.focus({preventScroll:true});return;
 }
 if(parent&&document.activeElement===parent&&['ArrowRight','Enter'].includes(e.key)){
  handled();parent.click();parent.nextElementSibling.querySelector('button:enabled')?.focus({preventScroll:true});return;
 }
 if(e.key==='Escape'){handled();hideReadingMenus();return;}
 if((e.ctrlKey||e.metaKey)&&!e.altKey&&!e.shiftKey){
  const row=rows.find(row=>row.dataset.gesture==='Ctrl+'+e.key.toUpperCase());
  if(row){handled();if(!e.repeat)row.click();}
  return;
 }
 if(e.altKey||e.ctrlKey||e.metaKey)return;
 const access=rows.find(row=>row.dataset.accessKey===e.key.toUpperCase());
 if(access){handled();if(!e.repeat)access.click();return;}
 if(e.key==='Enter'){handled();if(!e.repeat&&index>=0)rows[index].click();return;}
 if([' ','ArrowLeft','ArrowRight'].includes(e.key)){handled();return;}
 if(rows.length&&['Tab','ArrowUp','ArrowDown'].includes(e.key)){
  handled();const step=e.key==='ArrowUp'||e.key==='Tab'&&e.shiftKey?-1:1;
  const next=index<0?(step>0?0:rows.length-1):(index+step+rows.length)%rows.length;
  rows[next].focus({preventScroll:true});rows[next].scrollIntoView({block:'nearest'});
 }
},true);
$('entries-dialog').addEventListener('keydown',event=>{
 if(event.key!=='Tab'||event.altKey||event.metaKey||event.isComposing)return;
 const editing=event.target.matches('.entry-question');
 if(editing!==event.ctrlKey)return;
 const stops=[...event.currentTarget.querySelectorAll('button:enabled,summary,textarea:enabled,input:enabled,[tabindex="0"]')]
  .filter(node=>!node.closest('[hidden]')&&($('entries-disclosure').open||!$('entries').contains(node)));
 const index=stops.indexOf(event.target);
 if(index<0)return;
 event.preventDefault();
 stops[(index+stops.length+(event.shiftKey?-1:1))%stops.length].focus();
});
function cycleWorkspaceTab(e){
 if($('annotation-editor').contains(e.target)||e.target.matches?.('.entry-question'))return;
 if(e.key!=='Tab'||!e.ctrlKey||e.altKey||e.metaKey||document.querySelector('dialog:modal'))return;
 e.preventDefault();
 e.stopPropagation();
 const current=openTabs.indexOf(activeView);
 if(e.repeat||current<0||openTabs.length<2)return;
 const next=openTabs[(current+(e.shiftKey?-1:1)+openTabs.length)%openTabs.length];
 const strip=$('workspace-tabs');
 const title=()=>[...strip.children].find(item=>item.dataset.tab===next);
 title()?.click();
 if(activeView===next&&state.conversations.some(item=>item.id===next))$('composer').focus({preventScroll:true});
 else title()?.focus();
}
document.addEventListener('keydown',cycleWorkspaceTab,true);
document.addEventListener('keydown',e=>{
 const key=e.key.toLowerCase();
 if(e.ctrlKey&&e.altKey&&key==='t'){e.preventDefault();openLab();}
 if((e.ctrlKey||e.metaKey)&&!e.altKey&&!e.shiftKey&&key==='f'){
  e.preventDefault();
  if(activeView==='history')$('history-search').focus();
  else if(!$('chat').hidden){
   cancelReadingRestore();
   const reopening=$('search').hidden;
   if(document.activeElement===findField)findOffset=findField.scrollLeft;
   $('search').hidden=false;findField.focus({preventScroll:true});findField.select();
   findField.scrollLeft=reopening?findField.scrollWidth:findOffset;
  }
 }
 if(e.altKey&&key==='a'){e.preventDefault();showAiMenu();return;}
 if(handleAiMenuKeys(e)){e.preventDefault();e.stopPropagation();return;}
 advanceComposerFocus(e);
 if(e.key==='Escape'){
  if(composerItems)return;
  const menu=document.querySelector('.reading-command-menu:not([hidden])');
  setAnswerMarking(false);hideAiMenu();closePopups(false,menu?.routesKeysThroughSource===true);
  if(!$('chat').hidden&&$('chat').contains(e.target)&&!$('search').hidden){
   e.preventDefault();$('search').hidden=true;$('composer').focus({preventScroll:true});
  }
 }
});
document.addEventListener('copy',e=>{if(e.target.closest('textarea,input'))return;const sel=window.getSelection();if(!sel?.rangeCount||sel.isCollapsed)return;const r=sel.getRangeAt(0),start=r.startContainer.nodeType===1?r.startContainer:r.startContainer.parentElement;const owner=readingSelectionOwner(start);
 if(owner?.matches('.question-text,.answer')&&r.startContainer===owner&&r.endContainer===owner&&r.startOffset===0&&r.endOffset===owner.childNodes.length){
  const text=serializeReadingClipboard(r.cloneContents(),true,false,true);
  e.clipboardData.setData('text/plain',text&&!text.endsWith('\n')?text+'\n':text);
 }else if(start.closest('.answer'))e.clipboardData.setData('text/plain',readingClipboardRange(wholeReadingFormulaRange(r)));
 else return;
 e.preventDefault();
});
$('restore').onclick=()=>{for(const id of [...requests.keys()])stopConversation(id);state=fresh();openTabs=[state.active];migrateSnapshots();persist();$('lab').close();showChat();renderConversation();requestAnimationFrame(()=>$('entries').scrollTop=$('entries').scrollHeight);};
$('close-lab').onclick=()=>$('lab').close();$('close-copy').onclick=()=>$('copy-dialog').close();
$('export').onclick=()=>{const blob=new Blob([JSON.stringify({basis:DATA.basis,provenance:DATA.provenance,scripted:DATA.playback,...state},null,2)],{type:'application/json'});const url=URL.createObjectURL(blob),a=document.createElement('a');a.href=url;a.download='texeed-baseline-transcript.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);};

// Text inputs share the source editor font, wrapping, logical line numbers and shortcuts.
function mountEditors(root){for(const field of root.querySelectorAll('textarea')){if(field.closest('.code-editor')||field.hasAttribute?.('data-inline-reference'))continue;const box=document.createElement('div');box.className='code-editor';field.before(box);const gutter=document.createElement('div');gutter.className='line-numbers';gutter.setAttribute('aria-hidden','true');gutter.innerHTML='<div></div>';box.append(gutter,field);if(field.id==='composer')box.append($('composer-actions'));field.wrap='soft';field.spellcheck=false;
 if(field.dataset.question){const b=document.createElement('button');b.type='button';b.className='editor-action';b.title='保存并关闭浮窗\nCtrl+Enter';b.setAttribute('aria-label','确认圈点 '+current().entries.find(e=>e.id===field.dataset.question)?.number);b.innerHTML=ICON_SEND;b.onclick=()=>confirmAnnotation(field.dataset.question);box.append(b);}
 field.addEventListener('input',()=>updateEditor(field));field.addEventListener('scroll',()=>{gutter.firstElementChild.style.transform='translateY(-'+field.scrollTop+'px)';});
 field.addEventListener('keydown',event=>{
  if(event.key==='Enter'&&(event.ctrlKey||(composerOnMac&&event.metaKey))&&!event.shiftKey&&!event.altKey&&(field.dataset.question||field.id==='annotation-input')){
   event.preventDefault();event.stopPropagation();const id=field.dataset.question||editing;
   if(!event.repeat&&!event.isComposing&&id)confirmAnnotation(id);
  }else if(event.key==='Tab'&&!event.isComposing&&!(event.ctrlKey||event.metaKey||event.altKey)){
   event.preventDefault();field.setRangeText((field.id==='composer'||field.id==='annotation-input')?'\t':'    ',field.selectionStart,field.selectionEnd,'end');
   field.dispatchEvent(new Event('input',{bubbles:true}));
  }
 });updateEditor(field);
 }}
function updateEditor(field){
 const box=field.closest('.code-editor');
 if(!box||!field.clientWidth)return;
 const style=getComputedStyle(field),measure=document.createElement('div');
 measure.className='editor-measure';
 measure.style.font=style.font;
 measure.style.lineHeight=style.lineHeight;
 measure.style.tabSize=style.tabSize;
 box.append(measure);
 const lineHeight=parseFloat(style.lineHeight)||24,lines=field.value.split('\n');
 if(field.id==='composer'){
  // Overlay scrollbars take no layout space. Test the full-width draft first
  // so deleting text can also release the rail and reclaim its width.
  if(field.offsetWidth){
   const height=field.clientHeight-parseFloat(style.paddingTop)-parseFloat(style.paddingBottom);
   let reserve=false;
   if(field.offsetWidth===field.clientWidth&&field.scrollHeight>field.clientHeight){
    reserve=lines.length*lineHeight>height;
    if(!reserve){
     measure.style.width=Math.max(1,field.offsetWidth-16)+'px';
     measure.textContent=field.value+'\u200b';
     reserve=measure.getBoundingClientRect().height>height;
    }
   }
   field.toggleAttribute('data-overlay-rail',reserve);
  }
  while(lines.length<3)lines.push('');
 }
 measure.style.width=(field.clientWidth-parseFloat(style.paddingLeft)-parseFloat(style.paddingRight))+'px';
 const heights=lines.map(line=>{measure.textContent=line||' ';return Math.max(lineHeight,measure.getBoundingClientRect().height);});
 measure.remove();
 if(field.id==='annotation-input')box.querySelector('.line-numbers').style.width='calc('+String(heights.length).length+'ch + 8px)';
 const labels=box.querySelector('.line-numbers>div');
 labels.innerHTML=heights.map((height,i)=>'<span style="height:'+height+'px">'+(i+1)+'</span>').join('');
 labels.style.transform='translateY(-'+field.scrollTop+'px)';
}
function restoreComposerHeight(){const editor=$('composer').closest('.code-editor');editor.style.height=Math.max(41,Math.min(composerHeights.get(current().id)||81,Math.max(41,$('chat').clientHeight*.65)))+'px';}
function resizeComposer(height){composerHeights.set(current().id,height);restoreComposerHeight();updateEditor($('composer'));}
function installComposerResize(){const grip=document.createElement('div');grip.className='composer-resize';grip.setAttribute('role','separator');grip.setAttribute('aria-orientation','horizontal');grip.setAttribute('aria-label','调整编辑栏高度');grip.tabIndex=0;const editor=$('composer').closest('.code-editor');editor.prepend(grip);let start;
 grip.onpointerdown=e=>{if(e.button!==0)return;e.preventDefault();start={y:e.clientY,height:editor.clientHeight};grip.setPointerCapture(e.pointerId);};
 grip.onpointermove=e=>{if(start)resizeComposer(start.height+start.y-e.clientY);};
 grip.onpointerup=grip.onpointercancel=()=>{start=null;};
 grip.onkeydown=e=>{if(['ArrowUp','ArrowDown','Home'].includes(e.key)){e.preventDefault();resizeComposer(e.key==='Home'?81:editor.clientHeight+(e.key==='ArrowUp'?20:-20));}};
}
$('thread').addEventListener('toggle',e=>{
 const entry=e.target,key=entry.dataset.activityRecord;
 if(!key||!entry.isConnected)return;
 if(entry.open){openActivityDetails.add(key);mountActivityCode(entry);}
 else openActivityDetails.delete(key);
},true);
$('thread').addEventListener('keydown',event=>{
 const title=event.target.closest('details.activity>summary');
 if(!title||event.ctrlKey||event.metaKey||event.altKey||event.shiftKey)return;
 if(event.key===' '||event.key==='Enter')event.preventDefault();
 if(event.key==='Enter'&&!event.repeat){
  const details=title.parentElement;details.open=!details.open;
  if(details.open)mountActivityCode(details);
 }
});
function refreshEditors(){document.querySelectorAll('.code-editor textarea').forEach(updateEditor);}
function summarizeSnapshot(e){return e.summary||contextText(e).replace(/\s+/g,' ').slice(0,48)||e.question.trim().slice(0,48)||'圈选内容';}
function migrateSnapshots(){
 if(state.snapshotVersion)return;
 for(const c of state.conversations)for(const t of c.turns){
  if(t.annotations?.length||t.prompt!==undefined)continue;
  let prompt='\n'+t.question+'\n';
  const labels=e=>['#'+e.number+' · '+e.title,e.title];
  const matched=c.entries.filter(e=>['已完成','提交中','未完成，可重试','上次提交未完成，可重试'].includes(e.state)&&labels(e).some(label=>prompt.includes('\n'+label+'：'+e.question+'\n')));
  if(!matched.length)continue;
  for(const e of matched)for(const label of labels(e))prompt=prompt.replace('\n'+label+'：'+e.question+'\n','\n');
  t.prompt=prompt.replace(/^\n|\n$/g,'');t.annotations=clone(matched).map(e=>({...e,block:null,summary:e.summary||e.question}));
 }
 state.snapshotVersion=1;
}
function reconcileSentEntries(){for(const c of state.conversations.filter(c=>c.entries.length&&conversationStorage.loaded(c))){const sent=new Map(c.turns.flatMap(t=>t.annotations||[]).map(e=>[e.id,e]));c.entries=c.entries.filter(e=>{const old=sent.get(e.id);return branchOriginEntry(e)||!old||['question','title','sources','pdf','quote','commentImages'].some(k=>JSON.stringify(e[k])!==JSON.stringify(old[k]));});}}
// One discrete wheel event moves the innermost scrollable text or list by 48 DIP.
// Only a subsequent event at the boundary can transfer to the outer list.
function scrollComposerItems(event){
 const dy=event.deltaY;
 if(!dy||event.ctrlKey||event.metaKey||Math.abs(event.deltaX)>Math.abs(dy))return;
 if(event.deltaMode!==WheelEvent.DOM_DELTA_LINE &&
    !(event.deltaMode===WheelEvent.DOM_DELTA_PIXEL && dy%120===0))return;
 const list=event.currentTarget, inner=event.target.closest('.reference-original,.entry-question');
 const host=inner && (dy<0 ? inner.scrollTop>0 : inner.scrollTop+inner.clientHeight<inner.scrollHeight-0.5) ? inner : list;
 event.preventDefault();
 const step=Math.sign(dy)*48;
 if(host.pendingWheel===step)return;
 host.pendingWheel=step;
 host.scrollTop+=step;
 requestAnimationFrame(()=>{host.pendingWheel=0;});
}
$('branch-children').addEventListener('wheel',scrollComposerItems,{passive:false});
for(const list of document.querySelectorAll('.composer-items .entries-scroll,.composer-queue-list')){
 list.addEventListener('wheel',scrollComposerItems,{passive:false});
 list.addEventListener('scroll',event=>{
  const host=event.target;
  if(host!==list&&!host.matches('.reference-original'))return;
  host.classList.add('items-scrolling');
  clearTimeout(host.itemsIdle);
  host.itemsIdle=setTimeout(()=>{host.classList.remove('items-scrolling');delete host.itemsIdle;},500);
 },true);
 // A pointer press on the already focused checkbox must dismiss the keyboard adorner.
 list.addEventListener('pointerdown',event=>{
  if(event.target.matches('input[type=checkbox]'))event.target.classList.add('pointer-check');
 });
 list.addEventListener('focusout',event=>event.target.classList.remove('pointer-check'));
}
function positionComposerItems(){
 if(!composerItems)return;
 const {popup,anchor}=composerItems,r=anchor.getBoundingClientRect(),area=$('chat').getBoundingClientRect();
 if(!r.width){closeComposerItems();return;}
 const width=Math.min(innerWidth,480,Math.max(230,area.width-24));
 popup.style.width=width+'px';
 popup.style.setProperty('--items-scroll-limit',Math.min(260,Math.max(40,area.height*.35))+'px');
 if(popup.id==='entries-dialog')fitReferenceFormulas(popup);
 const height=popup.getBoundingClientRect().height,above=r.top-height;
 popup.style.left=Math.max(0,Math.min(r.left,innerWidth-width))+'px';
 popup.style.top=(above>=0?above:r.bottom+height<=innerHeight?r.bottom:Math.max(0,Math.min(r.top,innerHeight-height)))+'px';
}
const composerItemsResize=new ResizeObserver(positionComposerItems);
function closeComposerItems(id,clearFocus=false){
 if(!composerItems||(id&&composerItems.popup.id!==id))return;
 const {popup,anchor}=composerItems;
 composerItems=null;
 composerItemsResize.disconnect();
 anchor.setAttribute('aria-expanded','false');
 popup.hidePopover();
 if(popup.id==='attachments-dialog')popup.querySelectorAll('.attachment-images').forEach(group=>group.replaceChildren());
 if(clearFocus)document.activeElement?.blur();
}
function openComposerItems(id,anchorId){
 const wasOpen=composerItems?.popup.id===id;
 closePopups(true);
 if(wasOpen)return;
 const popup=$(id),anchor=$(anchorId);
 composerItems={popup,anchor,openingCapture:true};
 anchor.setAttribute('aria-expanded','true');
 anchor.focus({preventScroll:true});
 popup.showPopover();
 positionComposerItems();
 for(const changed of [popup,$('chat')])composerItemsResize.observe(changed);
}
window.addEventListener('resize',positionComposerItems);
document.addEventListener('pointerdown',event=>{
 const hit=event.target;
 composerItemsFocusOnly=null;
 if(!composerItems||$('image-viewer').open)return;
 if(composerItems.popup.contains(hit)){
  if(event.button===0&&hit.closest('.pdf-region,.branch-reference-excerpt,.reference-formula,.reference-caption')){
   composerItems.openingCapture=false;
   $('entries').focus({preventScroll:true});
   event.preventDefault();
   return;
  }
  if(event.button===0&&hit.closest('button,input,textarea,summary'))composerItems.openingCapture=false;
  return;
 }
 if(event.button===0&&composerItems.anchor.contains(hit))return;
 const itemButton=hit.closest('.composer-badges > button,#options-button');
 if(event.button===0&&itemButton&&composerItems.openingCapture){
  composerItems.openingCapture=false;
  composerItemsFocusOnly=itemButton;
  itemButton.focus({preventScroll:true});
  event.preventDefault();
  return;
 }
 if(hit.closest('#options-button'))return;
 closeComposerItems();
},true);
document.addEventListener('click',event=>{
 if(event.detail&&composerItemsFocusOnly?.contains(event.target)){
  composerItemsFocusOnly=null;
  event.preventDefault();event.stopImmediatePropagation();
 }
},true);
$('entries-button').onclick=()=>{renderEntries();openComposerItems('entries-dialog','entries-button');refreshEditors();};
$('close-entries').onclick=()=>closeComposerItems('entries-dialog',true);
function attachmentPath(name){
 const end=/[\\/]$/.test(name)?name.slice(-1):'',stem=end?name.slice(0,-1):name;
 const split=Math.max(stem.lastIndexOf('/'),stem.lastIndexOf('\\'));
 const prefix=split>=0?stem.slice(0,split):end?'':stem;
 const middle=split>=0?stem[split]:'',leaf=split>=0||end?stem.slice(split+1):'';
 return '<span class="attachment-path" title="'+esc(name)+'"><i class="path-prefix">'+esc(prefix)+'</i><i>'+esc(middle)+'</i>'+
  '<i class="path-leaf"><bdi>'+esc(leaf)+'</bdi></i><i>'+esc(end)+'</i></span>';
}
const attachmentLeafResize=new ResizeObserver(changes=>{
 for(const {target,contentRect} of changes){
  target.classList.toggle('clipped',target.firstChild.getBoundingClientRect().width>contentRect.width+.1);
 }
});
function renderAttachments(opening=false){
 attachmentLeafResize.disconnect();
 const files=current().prototypeAttachments||[];
 $('attachments-button').textContent='附件 · '+files.reduce((n,file)=>n+(file.pastedImages?.length||1),0);
 $('attachments-list').innerHTML=files.map((file,index)=>{
  const check='<input type="checkbox" data-attachment-selection="'+index+'" aria-label="选择 '+esc(file.name)+'" '+(file.selected!==false?'checked':'')+'>'+itemCheckMark();
  const origin=file.formOrigin?'<div class="attachment-origin">'+esc(file.formOrigin)+'</div>':'';
  if(file.pastedImages?.length){
   if(!opening&&!$('attachments-dialog').matches(':popover-open'))return '<li>'+check+'粘贴的图片</li>';
   const rows=file.pastedImages.map((url,n)=>'<div class="comment-picture"><button type="button" data-remove-attachment="'+index+'" data-image="'+n+'" title="移除此图片" aria-label="移除此图片">×</button>'+
    (/^data:image\/(?:png|jpeg|webp|gif);base64,/i.test(url)?'<img alt="粘贴的图片" src="'+esc(url)+'">':'图片无法显示')+'</div>').join('');
   return '<li>'+check+'<div class="attachment-pictures">'+origin+'<div tabindex="0" class="attachment-files"></div><div class="attachment-picture-title">粘贴的图片</div><div tabindex="0" class="attachment-images">'+rows+'</div></div></li>';
  }
  return '<li>'+check+(origin?'<div class="attachment-with-origin">'+origin:'')+'<div class="attachment-files" tabindex="0" title="'+esc(file.name)+'">'+
   (/^data:image\/png;base64,/i.test(file.thumbnail||'')?'<img alt="图片附件：'+esc(file.name)+'" src="'+esc(file.thumbnail)+'">':'')+
   attachmentPath(file.name)+'<button type="button" data-remove-attachment="'+index+'" title="移除此附件" aria-label="移除 '+esc(file.name)+'">×</button></div>'+(origin?'</div>':'')+'</li>';
 }).join('');
 for(const leaf of $('attachments-list').querySelectorAll('.path-leaf'))if(leaf.textContent)attachmentLeafResize.observe(leaf);
}
$('attachments-list').addEventListener('load',event=>{
 const img=event.target;
 if(img.matches('.comment-picture img')&&img.naturalHeight)img.style.maxWidth=(140*img.naturalWidth/img.naturalHeight)+'px';
},true);
$('attachments-list').addEventListener('pointerdown',event=>{
 if(event.button!==0||event.target.closest('input,button'))return;
 if(event.target.closest('li')){
  event.preventDefault();
  $('attachments-list').focus({preventScroll:true});
 }
});
$('attachments-dialog').addEventListener('keydown',event=>{
 if(event.key!=='Tab'||event.altKey||event.ctrlKey||event.metaKey)return;
 const stops=[...event.currentTarget.querySelectorAll('button,input,[tabindex="0"]')].filter(el=>el.id!=='attachments-list'||el.childElementCount);
 const i=stops.indexOf(document.activeElement);
 event.preventDefault();
 stops[(i+stops.length+(event.shiftKey?-1:1))%stops.length].focus();
});
$('composer').addEventListener('paste',event=>{
 const image=[...event.clipboardData.items].find(item=>/^image\/(?:png|jpeg|webp|gif)$/i.test(item.type))?.getAsFile();
 if(!image)return;
 event.preventDefault();
 if(image.size>8*1024*1024){status('单张图片最多 8 MB。');return;}
 const c=current(),reader=new FileReader();
 reader.onload=()=>{
  if(!appendAttachments(c,[{name:'粘贴的图片',size:image.size,pastedImages:[reader.result]}]))return;
  if(c===current())renderAttachments();
 };
 reader.readAsDataURL(image);
});
$('attachments-button').onclick=()=>{renderAttachments(true);openComposerItems('attachments-dialog','attachments-button');};
$('close-attachments').onclick=()=>closeComposerItems('attachments-dialog',true);
const prototypeAttachmentInputs={upload:'prototype-attachments',reference:'prototype-attachment-references',directory:'prototype-directory-reference'};
const attachmentDestinations=new WeakMap();
function choosePrototypeAttachment(kind){
 const c=current();
 $('options-button').focus({preventScroll:true});
 if(kind==='directory'&&typeof window.showDirectoryPicker==='function'){
  window.showDirectoryPicker().then(handle=>{
   if(c===current())storePrototypeAttachmentPaths(c,[{name:handle.name+'/',size:0,kind:'directory'}]);
  }).catch(error=>{
   if(c!==current())return;
   $('options-button').focus({preventScroll:true});
   if(error.name!=='AbortError')status('浏览器未提供所选目录。');
  });
  return;
 }
 const input=$(prototypeAttachmentInputs[kind]);
 attachmentDestinations.set(input,c);
 input.click();
}
function prototypeAttachmentDestination(input){
 const c=attachmentDestinations.get(input)||current();
 attachmentDestinations.delete(input);
 return c===current()?c:null;
}
function storePrototypeAttachmentPaths(c,paths){
 if(!paths.length)return;
 if(!appendAttachments(c,paths))return;
 renderAttachments();
 status(paths[0]?.kind==='reference'?'文件路径已添加到附件列表。':'附件已添加到附件列表。');
 $('composer').focus({preventScroll:true});
}
for(const [kind,id] of Object.entries(prototypeAttachmentInputs)){
 const input=$(id);
 input.addEventListener('cancel',()=>{
  if(prototypeAttachmentDestination(input))$('options-button').focus({preventScroll:true});
 });
 if(kind==='upload')continue;
 input.onchange=()=>{
  const c=prototypeAttachmentDestination(input),files=[...input.files];
  input.value='';
  if(!c)return;
  if(kind==='directory'){
   const name=files[0]?.webkitRelativePath.split('/')[0];
   if(name)storePrototypeAttachmentPaths(c,[{name:name+'/',size:0,kind}]);
  }else storePrototypeAttachmentPaths(c,files.map(file=>({name:file.name,size:file.size,kind})));
 };
}
$('prototype-attachments').onchange=({target})=>{
 const fromMenu=attachmentDestinations.has(target);
 const c=prototypeAttachmentDestination(target);
 if(!c){target.value='';return;}
 const previous=c.prototypeAttachments;
 const uploads=Array.from(target.files,file=>({file,item:{name:file.name,size:file.size}}));
 appendAttachments(c,uploads.map(upload=>upload.item));
 target.value='';renderAttachments();
 if(fromMenu&&uploads.length&&c.prototypeAttachments!==previous){status('附件已添加到附件列表。');$('composer').focus({preventScroll:true});}
 for(const {file,item} of uploads)if(/^image\/(?:png|jpeg|webp|gif)$/i.test(file.type)&&file.size<=8_000_000){
  createImageBitmap(file).then(image=>{
   if(!c.prototypeAttachments?.includes(item)){image.close();return;}
   const canvas=document.createElement('canvas'),ratio=Math.min(36/image.width,36/image.height,1);
   canvas.width=Math.max(1,Math.round(image.width*ratio));canvas.height=Math.max(1,Math.round(image.height*ratio));
   canvas.getContext('2d').drawImage(image,0,0,canvas.width,canvas.height);
   image.close();item.thumbnail=canvas.toDataURL('image/png');persist();
   if(current()===c){
    const index=c.prototypeAttachments.indexOf(item),row=$('attachments-list').children[index];
    if(row&&!row.querySelector('img')){
     const preview=new Image();preview.src=item.thumbnail;preview.alt='图片附件：'+item.name;
     row.querySelector('span').before(preview);
    }
   }
  }).catch(()=>{});
 }
};
$('attachments-list').onchange=event=>{
 const index=event.target.dataset.attachmentSelection,file=current().prototypeAttachments?.[Number(index)];
 if(!file)return;
 const previous=file.selected;
 file.selected=event.target.checked;
 if(!persist()){file.selected=previous;event.target.checked=previous!==false;}
};
$('attachments-list').onclick=event=>{
 const index=event.target.dataset.removeAttachment;if(index===undefined)return;
 const c=current(), previous=c.prototypeAttachments;
 const file=previous[Number(index)],image=event.target.dataset.image;
 if(image!==undefined&&file.pastedImages.length>1){
  c.prototypeAttachments=previous.map((item,i)=>i!==Number(index)?item:
   {...item,pastedImages:item.pastedImages.filter((_,n)=>n!==Number(image))});
 }else c.prototypeAttachments=previous.filter((_,i)=>i!==Number(index));
 if(!persist())c.prototypeAttachments=previous;
 else if(document.activeElement===event.target)event.target.blur();
 numberPending(c);
 renderAttachments();
 renderBubbles();
};
$('entries').addEventListener('click',event=>{
 const button=event.target.closest('[data-preview]');
 if(!button)return;
 const entry=current().entries.find(e=>e.id===button.dataset.preview),body=button.nextElementSibling;
 if(!entry)return;
 entry.contextExpanded=!entry.contextExpanded;
 button.setAttribute('aria-expanded',String(entry.contextExpanded));
 body.hidden=!entry.contextExpanded;
 if(entry.contextExpanded&&!body.dataset.rendered){body.innerHTML=referenceContextHtml(entry);body.dataset.rendered='true';}
 if(entry.contextExpanded)fitReferenceFormulas(body);
 persist();
});
$('entries').addEventListener('keydown',event=>{
 const field=event.target,id=field.dataset.question;
 if(!id)return;
 if(event.key==='Enter'&&(event.ctrlKey||composerOnMac&&event.metaKey)&&!event.shiftKey&&!event.altKey){
  event.preventDefault();event.stopPropagation();
  if(!event.repeat&&!event.isComposing)confirmAnnotation(id);
 }else if(event.key==='Tab'&&!event.isComposing&&!event.metaKey&&!event.ctrlKey&&!event.altKey){
  // AcceptsTab includes Shift+Tab inside the editable question.
  event.preventDefault();field.setRangeText('	',field.selectionStart,field.selectionEnd,'end');
  field.dispatchEvent(new Event('input',{bubbles:true}));
 }
});
$('entries').addEventListener('load',event=>{
 const image=event.target;
 if(image.matches('.comment-picture img,.pdf-region')&&image.naturalHeight)image.style.maxWidth=(140*image.naturalWidth/image.naturalHeight)+'px';
},true);
$('entries').addEventListener('contextmenu',event=>{
 if(event.target.matches('.comment-picture img'))event.preventDefault();
});
function inlineCommentImages(entry){
 return (entry.commentImages||[]).map((url,index)=>{
  const image=/^data:image\/(?:png|jpeg|webp|gif);base64,/i.test(url)
   ?'<img draggable="false" alt="批注图片" src="'+esc(url)+'">':'<span>图片无法显示</span>';
  return '<div class="comment-picture"><button data-remove-picture="'+index+'" title="移除此图片" aria-label="移除此图片">×</button>'+image+'</div>';
 }).join('');
}
$('entries').addEventListener('click',event=>{
 if(event.target.matches('.comment-picture img')){$('entries').focus({preventScroll:true});return;}
 const button=event.target.closest('[data-remove-picture]');
 if(!button)return;
 const owner=button.closest('[data-entry]'),entry=current().entries.find(item=>item.id===owner.dataset.entry);
 const index=Number(button.dataset.removePicture);
 if(!entry?.commentImages?.[index])return;
 const [saved]=entry.commentImages.splice(index,1);
 if(!persist()){entry.commentImages.splice(index,0,saved);return;}
 button.closest('.comment-picture').remove();
 owner.querySelectorAll('[data-remove-picture]').forEach((node,i)=>node.dataset.removePicture=i);
});
$('entries').addEventListener('paste',event=>{
 const id=event.target.dataset.question,entry=current().entries.find(item=>item.id===id);
 const blob=[...event.clipboardData.items].find(item=>/^image\/(?:png|jpeg|webp|gif)$/i.test(item.type))?.getAsFile();
 if(!entry||!blob)return;
 event.preventDefault();
 const limit='单张图片最多 8 MB，一条批注的图片合计最多约 12 MB。';
 if(blob.size>8*1024*1024){status(limit);return;}
 const reader=new FileReader();
 reader.onload=()=>{
  const used=(entry.commentImages||[]).reduce((total,url)=>total+(url.split(',')[1]?.length||0),0);
  if(used+Math.floor(blob.size*4/3)>16*1024*1024){status(limit);return;}
  (entry.commentImages||=[]).push(reader.result);
  if(!persist()){entry.commentImages.pop();return;}
  const images=$('entries').querySelector('[data-entry="'+CSS.escape(id)+'"] .entry-images');
  if(images)images.innerHTML=inlineCommentImages(entry);
 };
 reader.readAsDataURL(blob);
});
$('thread').addEventListener('click',event=>{const b=event.target.closest('button');if(!b)return;if(b.dataset.openChild){if(event.detail===0)rememberBranchSelection();openConversation(b.dataset.openChild);document.querySelector('.app').focus({preventScroll:true});return;}if(b.id==='branch-origin-return'||b.hasAttribute('data-back-origin')){returnBranchOrigin();return;}if(b.dataset.retryTurn){const conversation=current(),t=conversation.turns.find(turn=>turn.id===b.dataset.retryTurn);if(t?.decision?.interrupted)turnDecision.retry(conversation,t,event);else if(!running&&t&&t===conversation.turns.at(-1)&&turnEnd(t).incomplete){b.closest('.turn-footer')?.focus({preventScroll:true});send(t);}return;}if(b.dataset.file){openSource(b.dataset.file);return;}});
function toggleHeadingLink(link){
 const answer=link.closest('.answer'),turn=current().turns.find(t=>t.id===answer?.dataset.turn),p=$(link.dataset.section);
 if(!turn||!p)return;
 const id=p.id,offset=p.getBoundingClientRect().top;
 link.focus({preventScroll:true});turn.sections||={};turn.sections[id]=!turn.sections[id];persist(current());renderTurns();
 $('reader').scrollTop+=$(id).getBoundingClientRect().top-offset;saveReading();
}
$('thread').addEventListener('click',event=>{
 const link=event.target.closest('.heading-toggle');
 if(event.detail!==0||!link||event.ctrlKey||event.shiftKey||event.altKey||event.metaKey||event.target.closest('a,button')||!getSelection().isCollapsed)return;
 toggleHeadingLink(link);
});
function navigateReadingStops(event,start=event.target){
 if(event.altKey||event.ctrlKey||event.metaKey)return;
 const turn=start.closest('.turn');if(!turn)return;
 const heading=start.matches('.heading-toggle'),turnLink=start.matches('.same-turn-link:is([data-open-turn],[data-open-child])'),
       table=start.matches('.answer .table-wrap > table'),
       answer=start.matches('.answer')||table||start.matches('.answer .table-wrap:has(> .ordinary-answer-table)'),reply=start.matches('.turn-footer'),
       question=start.matches('.question'),sent=start.matches('.sent-time'),retry=start.matches('.retry-turn');
 if(heading&&(event.key==='Enter'||event.key===' ')&&!event.shiftKey){
  event.preventDefault();if(event.key==='Enter'&&!event.repeat)toggleHeadingLink(start);return;
 }
 if(event.key!=='Tab')return;
 // A focused editor handles its own traversal. The outer answer is a separate stop.
 if(answer&&start.querySelector('[contenteditable=true]'))return;
 const back=event.shiftKey,body=()=>turn.querySelector('.answer'),status=()=>turn.querySelector('.turn-footer[tabindex]'),
       sentTime=()=>turn.querySelector('.sent-time[tabindex]'),
       next=()=>turn.nextElementSibling?.querySelector('.question,.fold-number')||$('composer');
 const previous=turn.previousElementSibling;
 const target=heading||turnLink?(back?body():status()):answer?(back?(table?body():sentTime()):status()):
  retry?(back?status():next()):reply?(back?body():start.querySelector('.retry-turn')||next()):
  sent?(back?turn.querySelector('.question'):body()):
  question?(back?previous?.querySelector('.retry-turn')||previous?.querySelector('.turn-footer[tabindex],.fold-number'):sentTime()):null;
 if(!target)return;
 event.preventDefault();cancelReadingRestore();target.focus({preventScroll:true});
 if(turnLink&&back){
  const reader=$('reader').getBoundingClientRect(),y=target.getBoundingClientRect().top;
  if(y<reader.top||y>=reader.bottom)target.scrollIntoView({block:'start'});
 }else if(!((heading||table)&&back)&&$('reader').contains(target))target.scrollIntoView({block:'nearest'});
}
function ignoreRetrySpace(event){
 if(event.key===' '&&event.target.closest('[data-retry-turn],.composer-queue-row [data-action=retry]')){
  event.preventDefault();event.stopPropagation();
 }
}
$('thread').addEventListener('keydown',ignoreRetrySpace,true);
$('thread').addEventListener('keyup',ignoreRetrySpace,true);
$('composer-queue-items').addEventListener('keydown',ignoreRetrySpace,true);
$('composer-queue-items').addEventListener('keyup',ignoreRetrySpace,true);
$('thread').addEventListener('keydown',navigateReadingStops);
$('reader').addEventListener('keydown',event=>{
 if(event.target!==$('reader'))return;
 const menu=document.querySelector('.reading-command-menu:not([hidden])');
 if(menu?.routesKeysThroughSource&&menu.readingOwner)navigateReadingStops(event,menu.readingOwner);
});
// Persist answer and heading folds independently of activity disclosures.
$('thread').addEventListener('pointerdown',event=>{
 if(event.button!==0||event.ctrlKey||event.shiftKey||event.altKey||event.metaKey)return;
 if(event.target.closest('.same-turn-link[data-open-child]'))rememberBranchSelection();
 if(event.target.closest('[data-fold-run]')){event.preventDefault();return;}
 if(event.target.closest('.fold-line,.sent-time[data-toggle-turn]')){
  event.preventDefault();$('reader').focus({preventScroll:true});
 }
});
$('thread').addEventListener('dblclick',event=>{
 const hint=event.target.closest('[data-fold-run]')||event.target.closest('[data-fold-run-line]')?.querySelector('[data-fold-run]');
 if(hint){event.preventDefault();changeFoldRun(hint,false);return;}
 const divider=event.target.closest('[data-turn-divider]');
 if(!divider||event.target.closest('button,a'))return;
 event.preventDefault();
 const t=current().turns.find(t=>t.id===divider.dataset.turnDivider);if(t)toggleTurn(t,divider);
});
$('thread').addEventListener('click',event=>{
 const hint=event.target.closest('[data-fold-run]');
 if(hint&&event.detail===0)changeFoldRun(hint,true);
});
$('thread').addEventListener('keydown',event=>{
 if(event.key==='Tab'&&!event.shiftKey&&event.target.matches('.fold-number:not([data-fold-marker])')){
  event.preventDefault();$('thread').tabIndex=-1;$('thread').focus({preventScroll:true});return;
 }
 if(event.key!=='Enter'&&event.key!==' ')return;
 const hint=event.target.closest('[data-fold-run]')||
  (event.target.hasAttribute('data-fold-marker')&&event.target.closest('[data-fold-run-line]')?.querySelector('[data-fold-run]'));
 const id=event.target.dataset.toggleTurn;
 if(!hint&&!id)return;
 event.preventDefault();
 if(event.repeat)return;
 if(hint){changeFoldRun(hint,true);return;}
 const t=current().turns.find(t=>t.id===id);
 if(t)toggleTurn(t,event.target)?.focus({preventScroll:true});
});
$('thread').addEventListener('click',event=>{
 const link=event.target.closest('[data-open-turn]');if(!link)return;
 const turn=current().turns.find(t=>t.id===link.dataset.openTurn);if(!turn)return;
 link.focus({preventScroll:true});
 if(revealFoldedTurn(turn))renderTurns();
 scrollToReadingTarget($(turn.id+'-question'),'start');saveReading();
});
$('thread').addEventListener('click',event=>{
 const link=event.target.closest('[data-snapshot-turn]');if(link){event.preventDefault();showSnapshot(link);return;}
 const close=event.target.closest('[data-close-preview]');if(!close)return;
 const preview=$(close.dataset.closePreview+'-preview'),number=preview.dataset.number;
 hideSnapshot(preview);
 if(preview.classList.contains('attachment-preview'))return;
 document.querySelector('[data-snapshot-turn="'+close.dataset.closePreview+'"][data-snapshot-number="'+number+'"]').focus({preventScroll:true});
});
$('thread').addEventListener('keydown',event=>{
 const turn=event.target.closest('article.turn');
 const attachment=turn?.querySelector('.attachment-preview:not([hidden])');
 if(event.key==='Escape'){
  if(attachment){event.preventDefault();event.stopPropagation();hideSnapshot(attachment);return;}
  const preview=event.target.closest('.snapshot-preview');
  if(preview){event.preventDefault();preview.querySelector('[data-close-preview]').click();}
 }
 if(event.key==='Tab'&&!event.shiftKey&&attachment&&event.target.matches('.sent-summary')){
  event.preventDefault();attachment.querySelector('[data-close-preview]').focus({preventScroll:true});
 }
});
// Keep formula clicks in the reading surface.
$('annotation-input').addEventListener('input',()=>{const field=$('entries').querySelector('[data-question="'+editing+'"]');if(field)updateEditor(field);});
$('entries').addEventListener('input',event=>{if(event.target.dataset.question===editing)updateEditor($('annotation-input'));});
window.addEventListener('resize',()=>{restoreComposerHeight();refreshEditors();alignReadingInk(false);alignPendingIndicator();});


// Restore saved titles and reading anchors.
function shortTitle(value){return [...value.replace(/\s+/g,' ').trim()].slice(0,20).join('')||'新对话';}
function migrateReadingDesign(){if(state.readingDesignVersion===4)return;for(const c of state.conversations){c.title=shortTitle(c.title);}state.readingDesignVersion=4;}
function readingAnchor(id){let node=$(id);const seen=new Set();while(node?.dataset.joinedInto&&!seen.has(node.id)){seen.add(node.id);node=$(node.dataset.joinedInto);}return node;}
function equationIndex(turnId,nodes){
 const keys=new Map();
 const entries=Array.from(nodes,(math,i)=>{
  const source=math.dataset.tex||'',label=/\\label\{([^{}]+)\}/.exec(source)?.[1];
  const tag=/\\tag\*?\{([^{}]+)\}/.exec(source)?.[1]||String(i+1);
  const formula={id:turnId+'-eq-'+(i+1),turnId,tag,math};
  for(const key of new Set([label,tag,'eq-'+tag]))if(key)keys.set(key,keys.has(key)?null:formula);
  return formula;
 });
 return {entries,find(key){return keys.get(key);}};
}
// A folded turn has no DOM. Read its current published version only on a reference to it.
const referencedEquationIndexes=new WeakMap();
function publishedEquationIndex(turn){
 const version=turn.readingRevisions?.at(-1);
 const cached=referencedEquationIndexes.get(turn);
 if(cached&&cached.version===version&&cached.answer===turn.answer)return cached.index;
 const template=document.createElement('template');
 template.innerHTML=window.turnRevision?.html(turn)??svgHtml(turn);
 const index=equationIndex(turn.id,template.content.querySelectorAll('.equation .math'));
 referencedEquationIndexes.set(turn,{version,answer:turn.answer,index});return index;
}
function resolveEquationReference(key,sourceId,local){
 const qualified=/^([1-9]\d*):(.+)$/.exec(key);
 if(!qualified)return local.find(key);
 const turns=current().turns;
 const owner=turns.find(t=>t.id===sourceId),bound=owner?.equationReferenceTurns?.[key];
 const destination=bound?turns.find(t=>t.id===bound):turns[Number(qualified[1])-1];
 if(!destination)return null;
 const same=destination.id===sourceId;
 const found=(same?local:publishedEquationIndex(destination)).find(owner?.equationReferenceAliases?.[key]??qualified[2]);
 return found&&{...found,tag:same?found.tag:(turns.indexOf(destination)+1)+':'+found.tag};
}
function alignStructuredReadingProse(answer){
 for(const passage of answer.querySelectorAll(':scope > .passage')){
  const p=passage.querySelector(':scope > .passage-body > p');
  if(!p||p.firstElementChild?.classList.contains('reading-list-prose-ink'))continue;
  const ink=document.createElement('span');ink.className='reading-list-prose-ink';
  if(p.querySelector('.math[data-display="false"]'))ink.classList.add('with-inline-formula');
  ink.append(...p.childNodes);p.append(ink);
 }
}
function applyReadingListProjection(answer,projection){
 const items=[...answer.querySelectorAll('.passage-body li')];
 const passages=[...answer.querySelectorAll(':scope > .passage')];
 if(items.length!==projection.items.length)return; // Historic or edited markup can differ from this source.
 alignStructuredReadingProse(answer);
 const insets=new Map();
 for(const [index,item] of items.entries()){
  const {number,leading,root}=projection.items[index];
  const inherited=insets.get(item.parentElement.parentElement.closest('li'))||0;
  const layer=parseFloat(item.parentElement.style.getPropertyValue('--reading-list-indent'));
  if(!Number.isFinite(layer))continue;
  item.style.marginInlineStart=(leading-inherited-layer)+'px';
  item.dataset.readingListGroup=String(root);
  if(number!==null)item.dataset.listLabel=number+'.';
  insets.set(item,leading);
 }
 for(const rule of projection.leading){
  const passage=passages[rule.index],block=passage?.querySelector(':scope > .passage-body > '+rule.kind);
  if(!block||!passage.id.endsWith('-p'+rule.index))continue;
  block.style.marginInlineStart=rule.leading+'px';
  block.dataset.readingListGroup=String(rule.root);
  if(rule.beforeSibling)block.classList.add('leading-list-sibling');
 }
 for(const index of projection.joins){
  const passage=passages[index];
  if(passage?.id.endsWith('-p'+index))passage.classList.add('before-list-continuation');
 }
}
function prepareReadingLists(answer){
 for(const list of answer.querySelectorAll('.passage-body :is(ol,ul)')){
  if(list.dataset.readingList)continue;
  const items=[...list.children].filter(el=>el.tagName==='LI'),ordered=list.tagName==='OL';
  const start=ordered?Math.max(1,list.start):1,end=start+items.length-1;
  list.dataset.readingList=ordered?'ordered':'unordered';
  list.setAttribute('role','list');
  list.style.setProperty('--reading-list-indent',(27+(ordered?9*(String(end).length-1):0))+'px');
  for(const [index,item] of items.entries()){
   if(ordered)item.dataset.listLabel=(start+index)+'.';
   // A tight paragraph has inline children, unlike a loose item's <p>.
   // Move only its ink; the line/descendant blocks retain their own boxes.
   const inline=[];
   for(let node=item.firstChild;node;node=node.nextSibling){
    if(node.nodeType===Node.ELEMENT_NODE&&node.matches('p,ul,ol,pre,blockquote,table,div,hr,h1,h2,h3,h4,h5,h6'))break;
    inline.push(node);
   }
   if(inline.some(node=>node.textContent.trim()||node.nodeType===Node.ELEMENT_NODE)){
    const ink=document.createElement('span');ink.className='list-ink';
    item.insertBefore(ink,inline[0]);ink.append(...inline);
   }
   for(const body of item.querySelectorAll(':scope > :is(.list-ink,p)')){
    // Older cached answer HTML used a literal LF for a Markdown soft break.
    // Restore its visual break in place; preserve the LF and the saved offsets.
    for(const node of sourceTextNodes(body)){
     if(node.parentElement.closest('code,pre'))continue;
     const source=node.nodeValue,matches=[...source.matchAll(/\S[^\S\n]*\n(?=[^\S\n]*\S)/gu)];
     if(!matches.length)continue;
     const rendered=document.createDocumentFragment();let start=0;
     for(const match of matches){
      const edge=match.index+match[0].length-1;
      rendered.append(source.slice(start,edge),document.createElement('br'));start=edge;
     }
     rendered.append(source.slice(start));node.replaceWith(rendered);
    }
   }
  }
 }
}
const equationHorizontalPositions=new WeakMap();
$('thread').addEventListener('scroll',event=>{
 const math=event.target;
 if(!math.matches?.('.answer .equation > .math'))return;
 const equation=math.parentElement,scope=current();
 if(!equation.id)return;
 let positions=equationHorizontalPositions.get(scope);
 if(math.scrollLeft){
  if(!positions)equationHorizontalPositions.set(scope,positions=new Map());
  positions.set(equation.id,{source:math.dataset.tex,x:math.scrollLeft});
 }else positions?.delete(equation.id);
},true);
function prepareReadingLayout(answer){
 mountReadingPictureFlow(answer);
 prepareReadingLists(answer);
 if(answer.querySelector('.passage-body hr'))answer.classList.add('with-thematic-rule');
 if(answer.querySelector('.passage-body :is(hr,em,strong,s,pre)'))alignStructuredReadingProse(answer);
 answer.classList.toggle('has-fence',!!answer.querySelector('.passage-body > pre'));
 answer.classList.toggle('has-inline-code',!!answer.querySelector('.passage-body > p code'));
 answer.classList.toggle('has-inline-math',!!answer.querySelector('.passage-body > p .math[data-display="false"]'));
 for(const paragraph of answer.querySelectorAll('.passage-body blockquote > p')){
  if(paragraph.firstElementChild?.classList.contains('quote-ink'))continue;
  const ink=document.createElement('span');ink.className='quote-ink';ink.append(...paragraph.childNodes);paragraph.append(ink);
 }
 const tid=answer.dataset.turn;
 const positions=equationHorizontalPositions.get(current());
 const equations=answer.querySelectorAll('.equation'),bodySize=equations.length?parseFloat(getComputedStyle(answer).fontSize):0;
 const local=equationIndex(tid,Array.from(equations,eq=>eq.querySelector('.math')));
 for(const link of answer.querySelectorAll('a[href^="#"]:not([data-snapshot-turn])')){
  let label=link.getAttribute('href').slice(1);
  try{label=decodeURIComponent(label);}catch{}
  const destination=local.find(label);
  if(destination){
   link.dataset.equationRef=destination.id;link.dataset.equationTurn=destination.turnId;link.dataset.direct='true';
   link.title='跳转到公式 '+label;
  }else{
   link.dataset.missingEquation=label;link.title='跳转到公式 '+label;
  }
 }
 for(const [i,eq] of equations.entries()){const number=eq.querySelector('.equation-number'),math=eq.querySelector('.math');
  const source=math.dataset.tex,target=local.entries[i],tag=target.tag;
  eq.id=target.id;number.textContent='('+tag+')';
  if(math.querySelector('.render-fallback')&&/\\(?:label|tag\*?)\{/.test(source)){
   const clean=source.replace(/\\(?:label|tag\*?)\{[^{}]+\}/g,'').trim();
   math.innerHTML=renderRichText('$$'+clean+'$$',true);
  }
  const prior=positions?.get(eq.id);
  if(prior?.source===source)math.scrollLeft=prior.x;
  const tex=math.dataset.tex,svg=math.querySelector('svg'),width=svg?parseFloat(svg.getAttribute('width'))*bodySize:math.scrollWidth*bodySize/parseFloat(getComputedStyle(math).fontSize);
  if(eq.hasAttribute('data-reading-explicit-display')||width>bodySize*5||/=|\\(?:eq|neq|equiv|leq|geq)/.test(tex))continue;
  const passage=eq.closest('.passage'),previous=passage.previousElementSibling,following=passage.nextElementSibling,prevP=previous?.querySelector('.passage-body>p'),nextP=following?.querySelector('.passage-body>p');
  const anchor=eq.id;eq.removeAttribute('id');math.id=anchor;math.dataset.display='false';
  if(prevP&&!previous.dataset.readingHidden){prevP.append(' ',math,' ');passage.dataset.readingHidden='true';passage.dataset.joinedInto=previous.id;if(nextP&&!following.dataset.readingHidden){prevP.append(...nextP.childNodes);following.dataset.readingHidden='true';following.dataset.joinedInto=previous.id;}}
  else {const p=document.createElement('p');p.append(math);eq.replaceWith(p);}
 }
 answer.querySelectorAll('.math').forEach(m=>m.removeAttribute('tabindex'));
 if(!equations.length&&!/\\(?:eqref|ref)\{|公式\s*[（(]\d+:/.test(answer.textContent))return;
 const pattern=/(?<!\\)\\(eqref|ref)\{([^{}\r\n]+)\}|公式\s*[（(](\d+(?::\d+)?)[)）]/g;
 const walker=document.createTreeWalker(answer,NodeFilter.SHOW_TEXT),nodes=[];
 while(walker.nextNode()){
  const node=walker.currentNode;
  if(/\\(?:eqref|ref)\{|公式\s*[（(]/.test(node.data)&&!node.parentElement.closest('.math,code,button,a,.equation-number'))nodes.push(node);
 }
 for(const node of nodes){
  const fragment=document.createDocumentFragment();let start=0;
  for(const match of node.data.matchAll(pattern)){
   const key=match[2]||match[3],qualified=/^[1-9]\d*:.+/.test(key);
   const target=resolveEquationReference(key,tid,local);
   if(!target&&match[3])continue;
   const link=document.createElement('button'),direct=match[1]!=='eqref'&&!qualified;
   link.type='button';link.className='equation-ref';link.tabIndex=-1;link.dataset.equationRef=target?.id??'';link.dataset.equationTurn=target?.turnId??'';
   link.dataset.equationCaption=target?.tag??key+' ?';
   if(qualified)link.dataset.qualified='true';
   if(direct)link.dataset.direct='true';
   link.textContent=match[3]?match[0]:match[1]==='ref'?link.dataset.equationCaption:'('+link.dataset.equationCaption+')';
   link.title=direct?'跳转到公式 '+key:'单击预览公式，双击跳转。Enter 预览，Ctrl+Enter 跳转。';
   if(!target&&direct)link.dataset.missingEquation=key;
   if(!direct)link.setAttribute('aria-expanded','false');
   fragment.append(node.data.slice(start,match.index),link);start=match.index+match[0].length;
  }
  if(start){fragment.append(node.data.slice(start));node.replaceWith(fragment);}
 }
}
function jumpToEquation(b,{center=false}={}){const id=b.dataset.equationRef,turn=current().turns.find(t=>t.id===b.dataset.equationTurn);
 if(!turn){if(!b.dataset.direct)previewEquation(b);return;}
 closeEquationPreview();cancelReadingRestore();
 if(b.dataset.qualified&&window.turnRevision?.leaveForEquation(turn)===false)return;
 const source=b.closest?.('.turn');
 const focusedIndex=b===document.activeElement&&source?[...source.querySelectorAll('[data-equation-ref]')].indexOf(b):-1;
 function refresh(){
  renderTurns(true);
  if(focusedIndex>=0)$(source.id)?.querySelectorAll('[data-equation-ref]')[focusedIndex]?.focus({preventScroll:true});
 }
 if(revealFoldedTurn(turn))refresh();
 const target=$(id);if(!target?.closest('.answer'))return;
 if(revealHeadingAncestors(turn,target)){persist(current());refresh();}
 queueReadingNavigation(()=>{const target=$(id);if(!target)return;
  if(center){scrollToReadingTarget(target,'center');saveReading();return;}
  const reader=$('reader'),view=reader.getBoundingClientRect(),rect=target.getBoundingClientRect();
  lastReaderBounds=view;readerRounding=0;chromeScrollOffset=null;
  const start=rect.top-view.top,end=rect.bottom-view.top,height=reader.clientHeight;
  const movement=b.dataset.qualified?start-24:start<=0&&end>=height?0:start<0?Math.max(start,end-height):end>height?Math.min(start,end-height):0;
  if(Math.abs(movement)>.5)reader.scrollTop+=movement;
  saveReading();
 });
}
let equationPreviewLink=null,equationPreviewAnchor=null;
function closeEquationPreview(){
 if(!equationPreviewLink)return;
 equationPreviewLink.setAttribute('aria-expanded','false');equationPreviewLink=null;equationPreviewAnchor=null;
 $('equation-preview')?.remove();
}
function previewEquation(link,snapshot){
 if(equationPreviewLink===link)return;
 closeEquationPreview();
 const host=snapshot?link.closest('dialog'):document.body;
 if(!host)return;
 let original;
 if(snapshot){
  if(snapshot.tex){
   const source=document.createElement('template');
   source.innerHTML=renderRevisionFormula({tex:snapshot.tex,display:true,raw:'$$'+snapshot.tex+'$$'});
   original=source.content.firstElementChild;
  }
 }else{
  const target=$(link.dataset.equationRef),turn=current().turns.find(t=>t.id===link.dataset.equationTurn);
  original=(target?.matches('.math')?target:target?.querySelector('.math'))||
   (turn&&publishedEquationIndex(turn).entries.find(eq=>eq.id===link.dataset.equationRef)?.math);
 }
 const popup=document.createElement('aside');
 popup.id='equation-preview';popup.setAttribute('aria-label','公式预览');
 if(original){
  const content=original.cloneNode(true);
  content.removeAttribute('id');content.removeAttribute('tabindex');content.dataset.display='true';
  content.classList.remove('has-reading-horizontal-rail','scroll-active');
  content.querySelectorAll('.reading-horizontal-rail').forEach(rail=>rail.remove());
  if(content.querySelector('.render-fallback'))content.innerHTML=renderRichText('$$'+content.dataset.tex.replace(/\\(?:label|tag\*?)\{[^{}]+\}/g,'').trim()+'$$',true);
  // SVG glyphs must resolve within the preview even when their original heading is folded.
  for(const def of content.querySelectorAll('svg [id]'))def.id='equation-preview-'+def.id;
  for(const use of content.querySelectorAll('svg use'))for(const attr of use.attributes)
   if(attr.localName==='href'&&attr.value.startsWith('#'))attr.value='#equation-preview-'+attr.value.slice(1);
  const body=document.createElement('div'),number=document.createElement('span');
  body.className='equation-preview-body';body.append(content);
  number.className='equation-number';number.textContent='('+(snapshot?.caption??link.dataset.equationCaption)+')';
  popup.append(body,number);host.append(popup);prepareReadingMath(body);
 }else{popup.classList.add('equation-preview-missing');popup.textContent='未找到引用的公式';host.append(popup);}
 const anchor=link.getBoundingClientRect(),owner=snapshot?host:document.documentElement;
 const readingWidth=(link.closest('.answer,.revision-preview')??$('reader')).getBoundingClientRect().width;
 popup.style.maxWidth=Math.max(100,Math.min(owner.clientWidth-16,readingWidth))+'px';
 popup.style.setProperty('--equation-preview-limit',Math.max(80,owner.clientHeight*.65)+'px');
 popup.style.maxHeight='var(--equation-preview-limit)';
 const width=popup.getBoundingClientRect().width,height=popup.getBoundingClientRect().height,gap=3;
 let top=anchor.bottom+gap;
 if(top+height>innerHeight&&anchor.top+gap-height>=0)top=anchor.top+gap-height;
 popup.style.top=Math.max(0,Math.min(top,innerHeight-height))+'px';
 popup.style.left=Math.max(0,Math.min(anchor.left,innerWidth-width))+'px';
 link.setAttribute('aria-expanded','true');equationPreviewLink=link;equationPreviewAnchor=anchor;
}
let equationPress=null;
$('thread').addEventListener('click',event=>{
 const missing=event.target.closest('[data-missing-equation]');
 if(missing){event.preventDefault();missing.title='未找到公式：'+missing.dataset.missingEquation;return;}
 const link=event.target.closest('[data-equation-ref]');if(!link)return;
 event.preventDefault();
 if(link.dataset.direct)jumpToEquation(link);
 else if(event.detail===0)previewEquation(link);
});
$('thread').addEventListener('keydown',event=>{
 const link=event.target.closest('[data-equation-ref]');
 if(link&&event.ctrlKey&&!event.shiftKey&&!event.altKey&&!event.metaKey&&event.key==='Enter'){event.preventDefault();jumpToEquation(link);}
});
document.addEventListener('mousedown',event=>{
 equationPress=null;
 const link=event.target.closest('[data-equation-ref]:not([data-direct])');
 if(equationPreviewLink&&event.target!==equationPreviewLink&&!equationPreviewLink.contains(event.target)&&!event.target.closest('#equation-preview'))closeEquationPreview();
 if(!link||event.button!==0||event.ctrlKey||event.altKey||event.metaKey||event.shiftKey)return;
 event.preventDefault();
 const table=link.closest('.answer .table-wrap > table');
 if(table)table.tabIndex=-1;
 (table||link.closest('.answer')||$('reader')).focus({preventScroll:true});
 if(event.detail===2&&equationPreviewLink===link){jumpToEquation(link);return;}
 equationPress={link,x:event.clientX,y:event.clientY};
});
document.addEventListener('mouseup',event=>{
 const press=equationPress;equationPress=null;
 if(press&&press.link.contains(event.target)&&Math.abs(event.clientX-press.x)<=4&&Math.abs(event.clientY-press.y)<=4)
    previewEquation(press.link);
});
document.addEventListener('pointercancel',()=>{equationPress=null;});
document.addEventListener('keydown',event=>{
 if(event.key==='Escape'&&equationPreviewLink){closeEquationPreview();event.preventDefault();event.stopImmediatePropagation();}
},true);
document.addEventListener('scroll',event=>{
 if(!equationPreviewLink||!event.target.contains?.(equationPreviewLink))return;
 const bounds=equationPreviewLink.getBoundingClientRect();
 // A focus or reveal scroll from before the click can still be waiting for paint.
 if(bounds.top!==equationPreviewAnchor.top||bounds.left!==equationPreviewAnchor.left)closeEquationPreview();
},true);
window.addEventListener('resize',closeEquationPreview);
window.addEventListener('blur',closeEquationPreview);

function annotationLayoutChanged(){
 if(!annotationCanDrag||!editing){commitAnnotation();return;}
 sizeAnswerAnnotation();positionEditor();
 if(annotationViewportResized())refitAnnotationViewport();
}
window.addEventListener('resize',annotationLayoutChanged);
window.addEventListener('texeed-reading-layout',refitAnnotationViewport);
window.addEventListener('texeed-reading-thumb-press',()=>{annotationViewportRefit=null;});
const readingViewport=$('reader');
let lastReaderBounds=null,readerRounding=0,chromeScrollOffset=null;
let lastReadingColumnsWide=null;
new ResizeObserver(()=>{
 if(selectedMathParagraph||multilineSelection.size){
  const selection=getSelection();
  updateMathSelection(selection.rangeCount&&!selection.isCollapsed?selection.getRangeAt(0):null);
 }
 const bounds=readingViewport.getBoundingClientRect(),previous=lastReaderBounds;
 // The reader border box spans the shell, including the scrollbar.
 const columnsWide=bounds.width>=minimumColumnShellWidth,previousColumnsWide=lastReadingColumnsWide;
 lastReadingColumnsWide=columnsWide;
 if(previousColumnsWide!==null&&columnsWide!==previousColumnsWide&&readingViewport.querySelector('[data-reading-columns]')){
  const selection=getSelection();
  if(selection?.rangeCount&&!selection.isCollapsed&&readingViewport.contains(selection.anchorNode))selection.removeAllRanges();
  if(readingViewport.querySelector('[data-reading-columns] :is(h1,h2,h3,h4,h5,h6)'))renderTurns();
 }
 lastReaderBounds=bounds.height?bounds:null;
 if(previous&&bounds.width!==previous.width){
  fitInlineBranchButtons();
  readingViewport.querySelectorAll('.activity[open] .activity-code textarea').forEach(code=>code.onscroll());
  if(current().bookmarks?.length&&readingViewport.querySelector('[data-reading-columns]'))window.refreshUserBookmarkMarkers?.();
 }
 // Opening a toolbar above the transcript changes the screen origin of every visible row.
 // Read the current offset so that an intervening wheel movement is preserved.
 if(readingEndPinned()){
  readingViewport.scrollTop=readingViewport.scrollHeight;
  readerRounding=0;
 }else if(previous&&lastReaderBounds&&previous.width===bounds.width&&!restoring&&readingViewport.scrollTop>0){
  if(previous.top!==bounds.top){
   const previousOffset=readingViewport.scrollTop,wanted=previousOffset+bounds.top-previous.top+readerRounding;
   readingViewport.scrollTop=wanted;
   const offset=readingViewport.scrollTop,remainder=wanted-offset;
   if(offset!==previousOffset)chromeScrollOffset=offset;
   // Preserve fractional pixels across repeated opening and closing, but discard a clamped overscroll.
   readerRounding=Math.abs(remainder)<1?remainder:0;
  }
 }else readerRounding=0;
 annotationLayoutChanged();
}).observe(readingViewport);
for(const c of state.conversations)for(const e of c.entries)if(e.state==='提交中')e.state='上次提交未完成，可重试';

mountEditors(document);
let refreshSourcePins;
if(SOURCE_PIN_PREVIEW){
 document.body.classList.add('source-pin-demo');
 state.sourcePinDocuments ||= clone(sourcePinFixture);
 refreshSourcePins=mountSourcePins($('source-pin-preview'),state.sourcePinDocuments,{
  entries:()=>documentAnnotationTarget().entries,open:openDocumentAnnotation,save:persist,
  close:()=>{if(editing&&document.querySelector('[data-source-pin="'+CSS.escape(editing)+'"]'))commitAnnotation();}
 });
}
for(const c of state.conversations)if(openTabs.includes(c.id))void c.turns;
installComposerResize();installImageViewer();migrateSnapshots();reconcileSentEntries();migrateReadingDesign();
const restoredView=openTabs.includes(state.active)?state.active:openTabs.includes(state.activeView)?state.activeView:openTabs.at(-1);
activeView=null;
if(restoredView){
 if(!toolTab(restoredView)){state.active=restoredView;renderConversation();}
 showView(restoredView);
}else{$('chat').hidden=$('history').hidden=$('settings').hidden=$('relations-view').hidden=true;$('closed').hidden=false;renderTabs();}
persist();const fontsRestoreVersion=readingRestoreVersion;document.fonts.ready.then(()=>{refreshEditors();alignReadingInk.metrics?.clear();alignReadingInk.inkCache?.clear();alignReadingInk.axisCache?.clear();alignReadingInk();alignPendingIndicator();if(activeView===state.active)restoreReading(current().reading,fontsRestoreVersion);});
if(location.search.includes('tools=1'))openLab();
