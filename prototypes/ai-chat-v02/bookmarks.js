'use strict';
(function(){
 const ball=$('bookmark-ball'),panel=$('bookmark-panel'),search=$('bookmark-search'),list=$('bookmark-list'),chat=$('chat'),dialog=$('bookmark-dialog'),name=$('bookmark-name');
 let pending=null,items=[],automaticCache=[],selected=0,drag=null,citationScope=null;
 const active=()=>!chat.hidden&&activeView===state.active;
 const clamp=(n,min,max)=>Math.max(min,Math.min(max,n));
 let markerFrame=0,markerElements=[];
 function bookmarkText(root,item){
  const walker=document.createTreeWalker(root,NodeFilter.SHOW_TEXT),nodes=[];while(walker.nextNode())if(!walker.currentNode.parentElement.closest(item.offsetVersion===3?'.margin-notes,svg,.heading-marker,.turn-number,.equation-number,.same-turn-link':'.margin-notes,svg,.same-turn-link'))nodes.push(walker.currentNode);
  const text=nodes.map(n=>n.textContent).join('');let offset=Math.max(0,item.offset||0);
  if(item.offsetVersion!==2&&item.offsetVersion!==3){let old=0,now=0;for(const node of nodes){const marker=node.parentElement.closest('.heading-marker'),heading=marker?.closest('h1,h2,h3,h4,h5,h6'),answer=heading?.closest('.answer'),turn=answer&&current().turns.findIndex(t=>t.id===answer.dataset.turn),previous=heading&&turn>=0?'['+(turn+1)+':'+heading.tagName.toLowerCase()+']':node.textContent;const length=previous.length;if(offset<old+length){offset=now+Math.min(offset-old,node.length);break;}old+=length;now+=node.length;if(offset===old){offset=now;break;}}}
  return {nodes,text,at:text.startsWith(item.quote,offset)?offset:text.indexOf(item.quote,Math.max(0,offset-4))};
 }
 function bookmarkRange(item){
  const anchor=readingAnchor(item.block),root=item.scope==='answer'?anchor?.closest('.answer'):item.scope==='turn'?$(item.turn):anchor;
  if(!root||!item.quote)return null;
  if(item.scope==='media'){const media=root.querySelectorAll('.math,img,table')[item.mediaIndex];if(!media)return null;const range=document.createRange();range.selectNode(media);return range;}
  const {nodes,at}=bookmarkText(root,item);if(at<0)return null;
  const range=document.createRange();let base=0,started=false;for(const node of nodes){const end=base+node.length;if(!started&&at<end){range.setStart(node,at-base);started=true;}if(started&&at+item.quote.length<=end){range.setEnd(node,at+item.quote.length-base);return range;}base=end;}return null;
 }
 function drawUserBookmarkMarkers(){
  markerFrame=0;const thread=$('thread');markerElements.forEach(node=>node.remove());markerElements=[];
  const grouped=new Map(),leftEdge=$('reader').getBoundingClientRect().left;for(const item of current().bookmarks||[]){const range=bookmarkRange(item),start=range?.startContainer.parentElement,block=start?.closest('.passage,.question');if(!block||!thread.contains(block))continue;const rect=[...range.getClientRects()].find(r=>r.width&&r.height);if(!rect)continue;const box=block.getBoundingClientRect();let top=rect.top-box.top+(rect.height-13)/2;const key=block.id+'\n'+Math.round(top);if(!grouped.has(key)){const number=block.classList.contains('question')?block.querySelector(':scope>.turn-number')?.getBoundingClientRect():null;let right=null;if(number&&rect.top<number.bottom&&rect.bottom>number.top){if(number.left-12>=leftEdge)right=box.left-number.left+2;else{right=box.left-(number.left+number.width/2)-5;top=number.bottom-box.top+2;}}grouped.set(key,{block,top,right});}}
  for(const {block,top,right} of grouped.values()){const marker=document.createElement('span');marker.className='user-bookmark-marker';marker.setAttribute('aria-hidden','true');marker.style.top=top+'px';if(right!==null)marker.style.right='calc(100% + '+right+'px)';marker.innerHTML='<svg viewBox="0 0 10 13" aria-hidden="true"><path d="M1.5 1h7v11L5 9.7 1.5 12z"/></svg>';block.append(marker);markerElements.push(marker);}
 }
 window.refreshUserBookmarkMarkers=()=>{if(!markerFrame&&((current().bookmarks||[]).length||markerElements.length))markerFrame=requestAnimationFrame(drawUserBookmarkMarkers);};
 function position(){if(!active())return;const width=chat.clientWidth,height=chat.clientHeight,pos=state.bookmarkBall||{x:1,y:.18},maxX=Math.max(0,width-ball.offsetWidth),maxY=Math.max(0,height-ball.offsetHeight);ball.style.left=(clamp(pos.x,0,1)*maxX)+'px';ball.style.top=(clamp(pos.y,0,1)*maxY)+'px';placePanel();}
 function placePanel(){if(panel.hidden)return;const bw=ball.offsetWidth,pw=panel.offsetWidth,ph=panel.offsetHeight,x=ball.offsetLeft,y=ball.offsetTop;panel.style.left=clamp(x-pw-8,6,Math.max(6,chat.clientWidth-pw-6))+'px';if(x-pw-8<6)panel.style.left=clamp(x+bw+8,6,Math.max(6,chat.clientWidth-pw-6))+'px';panel.style.top=clamp(y,6,Math.max(6,chat.clientHeight-ph-6))+'px';}
 function defaults(){const result=[],order=new Map(current().turns.map((t,i)=>[t.id,i]));for(const answer of $('thread').querySelectorAll('.answer')){const turn=order.get(answer.dataset.turn);if(turn===undefined)continue;for(const passage of answer.querySelectorAll(':scope>.passage')){let headingIndex=0;for(const node of passage.querySelectorAll('h1,h2,h3,h4,h5,h6,.equation[id]')){if(node.matches('.equation')){const n=node.querySelector('.equation-number')?.textContent.replace(/\D/g,'');if(n)result.push({kind:'default',name:(turn+1)+':eq'+n,description:node.querySelector('.math')?.dataset.tex||'',turn:answer.dataset.turn,block:passage.id,target:node.id});}else{const marker=node.querySelector('.heading-marker')?.textContent;if(!marker)continue;result.push({kind:'default',name:marker.replace(/[\[\]]/g,''),description:node.querySelector('.heading-label')?.textContent||'',turn:answer.dataset.turn,block:passage.id,headingIndex:headingIndex++});}}}}return result;}
 function byDocument(a,b){const left=$(a.block),right=$(b.block);if(left&&right&&left!==right){const relation=left.compareDocumentPosition(right);if(relation&Node.DOCUMENT_POSITION_FOLLOWING)return -1;if(relation&Node.DOCUMENT_POSITION_PRECEDING)return 1;}const turns=current().turns,li=turns.findIndex(t=>t.id===a.turn),ri=turns.findIndex(t=>t.id===b.turn);return li-ri||(a.offset||0)-(b.offset||0);}
 function refresh(){const raw=search.value.trim().toLocaleLowerCase(),q=/^\[\d/.test(raw)?raw.slice(1).replace(/\]$/,''):raw,numeric=/^\d/.test(q),matches=x=>{if(!q)return true;const value=x.name.toLocaleLowerCase(),unwrapped=/^\[\d/.test(value)?value.slice(1).replace(/\]$/,''):value;return numeric?value.startsWith(q)||value.startsWith(raw)||unwrapped.startsWith(q):(value+' '+(x.description||'').toLocaleLowerCase()).includes(q);};const automatic=automaticCache.filter(matches),users=(current().bookmarks||[]).map(b=>({...b,kind:'user'})).filter(matches);users.sort(current().bookmarkSort==='dictionary'?(a,b)=>a.name.localeCompare(b.name,'zh'):byDocument);items=[...automatic,...users];selected=clamp(selected,0,Math.max(0,items.length-1));const row=(b,i)=>'<div class="bookmark-row"><button type="button" class="bookmark-target" data-bookmark="'+i+'" aria-selected="'+(selected===i)+'" title="'+esc(b.description||b.name)+'">'+esc(b.name)+(b.description?' · '+esc(b.description):'')+'</button>'+(b.kind==='user'?'<button class="bookmark-remove" type="button" data-remove-bookmark="'+esc(b.id)+'" aria-label="删除标签 '+esc(b.name)+'">×</button>':'')+'</div>';list.innerHTML='<div class="bookmark-section-head"><span>用户标签</span><select id="bookmark-sort" aria-label="用户标签排序"><option value="document">行文顺序</option><option value="dictionary">字典顺序</option></select></div>'+(users.map((b,i)=>row(b,i+automatic.length)).join('')||'<div class="bookmark-empty">没有匹配的标签</div>');$('bookmark-sort').value=current().bookmarkSort||'document';placePanel();}
 function open(focus){if(!active())return;panel.hidden=false;ball.setAttribute('aria-expanded','true');selected=0;automaticCache=[];refresh();if(focus){search.focus();search.select();}}
 function close(){panel.hidden=true;ball.setAttribute('aria-expanded','false');}
 function destination(item){const turn=current().turns.find(t=>t.id===item.turn);if(!turn)return status('书签所在轮次已不存在。');if(revealFoldedTurn(turn))renderTurns();const old=$(item.block),answer=old?.closest('.answer')||$(item.endBlock)?.closest('.answer');if(answer&&old){let stack=[];for(const p of answer.querySelectorAll(':scope>.passage')){const h=p.querySelector('h1,h2,h3,h4,h5,h6');if(h){const level=Number(h.tagName.slice(1));stack=stack.filter(x=>x.level<level);stack.push({level,id:p.id});}if(p===old||p.id===item.endBlock){for(const h of stack)if(turn.sections)turn.sections[h.id]=false;}}}renderTurns();close();queueReadingNavigation(()=>{const passage=readingAnchor(item.block),anchor=item.scope==='media'?passage?.querySelectorAll('.math,img,table')[item.mediaIndex]:Number.isInteger(item.headingIndex)?passage?.querySelectorAll('h1,h2,h3,h4,h5,h6')[item.headingIndex]:$(item.target)||passage;if(!anchor){status('书签所在内容已不存在。');return;}scrollToReadingTarget(anchor,'center');const target=item.scope==='answer'?anchor.closest('.answer'):item.scope==='turn'?$(item.turn):anchor;if(item.kind==='user'&&item.scope!=='media'&&item.quote&&target){const {nodes,at}=bookmarkText(target,item);if(at>=0){let start=at,end=at+item.quote.length,base=0,range=document.createRange(),started=false;for(const n of nodes){const len=n.length;if(!started&&start<=base+len){range.setStart(n,Math.max(0,start-base));started=true;}if(started&&end<=base+len){range.setEnd(n,Math.max(0,end-base));if(!item.questionSegment){const selection=window.getSelection();selection.removeAllRanges();selection.addRange(range);}const rect=range.getBoundingClientRect(),reader=$('reader').getBoundingClientRect();if(rect.height&&rect.top>=reader.top-2000&&rect.bottom<=reader.bottom+2000)$('reader').scrollTop+=rect.top-reader.top-reader.height/2;break;}base+=len;}}else status('标签原文已变化，已定位到所在段落。');}saveReading();});}
 function bookmarkRangeText(range){const content=range.cloneContents();content.querySelectorAll('.heading-marker,.turn-number,.equation-number,.margin-notes,svg,.same-turn-link').forEach(node=>node.remove());return content.textContent;}
 function currentSelection(event){
  const selection=window.getSelection(),media=event.target.closest('.math,img,table');
  const range=selection?.rangeCount&&!selection.isCollapsed?selection.getRangeAt(0):null;
  const wholeMedia=media&&range?.startContainer===media.parentNode&&range.endContainer===media.parentNode
   &&range.endOffset===range.startOffset+1&&media.parentNode.childNodes[range.startOffset]===media;
  if(!range||(media&&(!range.intersectsNode(media)||wholeMedia))){
   const block=media?.closest('.passage'),turn=block?.closest('.turn');
   if(!media||!block||!turn)return null;
   const quote=media.matches('.math')?media.dataset.tex||'公式':media.matches('img')?media.alt||'图片':media.textContent.trim()||'表格';
   return {turn:turn.id,block:block.id,scope:'media',mediaIndex:[...block.querySelectorAll('.math,img,table')].indexOf(media),quote};
  }
  const start=range.startContainer.nodeType===1?range.startContainer:range.startContainer.parentElement;
  const end=range.endContainer.nodeType===1?range.endContainer:range.endContainer.parentElement;
  const turn=start.closest('.turn');
  if(!turn||turn!==end.closest('.turn'))return null;
  const block=start.closest('.passage,.question')||turn,endBlock=end.closest('.passage,.question')||turn,answer=start.closest('.answer');
  const scope=block.contains(range.endContainer)?'block':answer&&answer===end.closest('.answer')?'answer':'turn';
  const root=scope==='answer'?answer:scope==='turn'?turn:block,prefix=range.cloneRange(),raw=bookmarkRangeText(range);
  prefix.selectNodeContents(root);prefix.setEnd(range.startContainer,range.startOffset);
  return {turn:turn.id,block:block.id,endBlock:endBlock.id,scope,quote:raw.trim(),offset:bookmarkRangeText(prefix).length+raw.length-raw.trimStart().length,offsetVersion:3};
 }
 function unavailable(){const selection=window.getSelection();if(!running?.turn||!selection?.rangeCount||selection.isCollapsed)return '';const range=selection.getRangeAt(0),turn=$(running.turn.id);if(!turn)return '';if([...turn.querySelectorAll('.streaming-answer,.answer')].some(node=>range.intersectsNode(node)))return '回答生成结束后可添加标签。';const question=turn.querySelector('.question');if(question&&range.intersectsNode(question)){if((running.turn.annotations||[]).length)return '带圈点的实时提问请在本轮结束后添加标签。';try{const saved=JSON.parse(localStorage.getItem(KEY)||'null'),conversation=saved?.conversations?.find(c=>c.id===current().id),stored=conversation?.turns?.find(t=>t.id===running.turn.id);if(!stored)return '提问正在保存，请稍后添加标签。';if((stored.prompt??stored.question)!==(running.turn.prompt??running.turn.question))return '当前实时提问在本轮结束后可添加标签。';}catch{return '提问正在保存，请稍后添加标签。';}}return '';}
 function clippedCitationRange(scope,range){
  if(!range||range.collapsed||!range.intersectsNode(scope))return null;
  const clip=range.cloneRange();
  if(!scope.contains(range.startContainer))clip.setStart(scope,0);
  if(!scope.contains(range.endContainer))clip.setEnd(scope,scope.childNodes.length);
  return clip;
 }
 function citationRange(scope){
  const selection=getSelection();
  return clippedCitationRange(scope,selection?.rangeCount?selection.getRangeAt(0):null);
 }
 function copyCitation(scope){
  const range=citationRange(scope);
  if(!range)return;
  const all=range.startContainer===scope&&range.endContainer===scope&&range.startOffset===0&&range.endOffset===scope.childNodes.length;
  const turn=current().turns.find(turn=>turn.id===scope.closest('.turn').id);
  const parts=[];
  for(const link of scope.querySelectorAll('.sent-summary')){
   const part=clippedCitationRange(link,range);
   if(!part)continue;
   if(part.startContainer===link&&part.endContainer===link&&part.startOffset===0&&part.endOffset===link.childNodes.length){
    const entry=turnAnnotations(turn)[Number(link.dataset.snapshotNumber)-1];
    if(entry?.quote){parts.push(entry.quote+(entry.question?.trim()?' · '+entry.question:''));continue;}
   }
   parts.push(serializeReadingClipboard(part.cloneContents()));
  }
  copy(parts.join('\n')+(all?'\n':''));
 }
 function showCitationMenu(event,scope){
  event.preventDefault();
  closePopups();citationScope=scope;
  const range=citationRange(scope),quote=range&&bookmarkRangeText(range).trim();
  pending=null;
  if(quote){
   const prefix=range.cloneRange();prefix.selectNodeContents(scope);prefix.setEnd(range.startContainer,range.startOffset);
   pending={turn:scope.closest('.turn').id,block:scope.id,scope:'block',questionSegment:scope.dataset.questionCitation,
     quote,offset:bookmarkRangeText(prefix).length,offsetVersion:3};
  }
  $('copy-citation').disabled=!range;$('bookmark-citation').disabled=!pending;
  showContextAt($('question-citation-menu'),event.clientX,event.clientY,true);
 }
 $('thread').addEventListener('contextmenu',event=>{
  const scope=event.target.closest('[data-question-citation]');
  if(scope)showCitationMenu(event,scope);
 });
 $('question-citation-menu').addEventListener('mousedown',event=>event.preventDefault());
 $('select-citations').onclick=()=>{
  if(!citationScope?.isConnected)return;
  const selection=getSelection(),range=document.createRange();
  range.selectNodeContents(citationScope);selection.removeAllRanges();selection.addRange(range);
  closePopups();
 };
 $('copy-citation').onclick=()=>{if(citationScope?.isConnected)copyCitation(citationScope);};
 $('thread').addEventListener('contextmenu',event=>{if(event.target.closest('.turn-footer,[data-question-citation]'))return;const reason=unavailable(),quote=window.getSelection()?.toString().trim(),inside=event.target.closest('.turn');pending=reason?null:currentSelection(event);const button=$('bookmark-selection'),note=$('bookmark-unavailable');button.disabled=!pending?.quote;note.hidden=!reason;note.textContent=reason;if(!event.target.closest('.answer')&&inside&&quote){event.preventDefault();context={quote,selected:true};closePopups();const menu=$('answer-menu');menu.hidden=false;menu.style.left=Math.min(event.clientX,innerWidth-menu.offsetWidth-6)+'px';menu.style.top=Math.min(event.clientY,innerHeight-menu.offsetHeight-6)+'px';$('annotate').disabled=true;$('copy-selection').disabled=false;$('copy-answer').disabled=true;}else{$('annotate').disabled=false;$('copy-answer').disabled=false;}});
 function nameBookmark(){if(!pending?.quote)return;closePopups();name.value=[...pending.quote.replace(/\s+/g,' ')].slice(0,120).join('');dialog.showModal();name.focus();name.select();}
 $('bookmark-selection').onclick=nameBookmark;
 $('bookmark-citation').onclick=nameBookmark;
 $('bookmark-cancel').onclick=()=>dialog.close();$('bookmark-form').onsubmit=event=>{event.preventDefault();const label=name.value.trim();if(!label||!pending)return;current().bookmarks||=[];current().bookmarks.push({...pending,id:crypto.randomUUID(),name:label});persist();dialog.close();pending=null;window.refreshUserBookmarkMarkers();};
 ball.addEventListener('pointerdown',event=>{if(event.button!==0)return;drag={id:event.pointerId,x:event.clientX,y:event.clientY,left:ball.offsetLeft,top:ball.offsetTop,moved:false};ball.setPointerCapture(event.pointerId);});
 ball.addEventListener('pointermove',event=>{if(!drag||drag.id!==event.pointerId)return;const dx=event.clientX-drag.x,dy=event.clientY-drag.y;if(Math.hypot(dx,dy)>3)drag.moved=true;if(!drag.moved)return;const maxX=Math.max(0,chat.clientWidth-ball.offsetWidth),maxY=Math.max(0,chat.clientHeight-ball.offsetHeight);state.bookmarkBall={x:maxX?clamp(drag.left+dx,0,maxX)/maxX:0,y:maxY?clamp(drag.top+dy,0,maxY)/maxY:0};position();});
 ball.addEventListener('pointerup',event=>{if(!drag||drag.id!==event.pointerId)return;const moved=drag.moved;drag=null;if(moved)persist();else if(panel.hidden)open(true);else close();});ball.addEventListener('pointercancel',()=>{drag=null;});ball.addEventListener('keydown',event=>{if(event.key==='Enter'||event.key===' '){event.preventDefault();if(panel.hidden)open(true);else close();}});
 search.addEventListener('input',()=>{selected=0;refresh();});search.addEventListener('keydown',event=>{if(event.isComposing)return;if(event.key==='ArrowDown'||event.key==='ArrowUp'){event.preventDefault();if(items.length){selected=(selected+(event.key==='ArrowDown'?1:-1)+items.length)%items.length;list.querySelectorAll('[data-bookmark]').forEach((node,i)=>node.setAttribute('aria-selected',String(i===selected)));list.querySelector('[aria-selected=true]')?.scrollIntoView({block:'nearest'});}}else if(event.key==='Enter'){event.preventDefault();if(items[selected])destination(items[selected]);}});
 list.addEventListener('click',event=>{const target=event.target.closest('[data-bookmark]'),remove=event.target.closest('[data-remove-bookmark]');if(target){const item=items[Number(target.dataset.bookmark)];if(item)destination(item);}else if(remove){current().bookmarks=(current().bookmarks||[]).filter(b=>b.id!==remove.dataset.removeBookmark);persist();refresh();window.refreshUserBookmarkMarkers();}});list.addEventListener('change',event=>{if(event.target.id==='bookmark-sort'){current().bookmarkSort=event.target.value;persist();refresh();}});
 document.addEventListener('keydown',event=>{if(event.ctrlKey&&!event.altKey&&!event.shiftKey&&event.key.toLowerCase()==='g'&&active()){event.preventDefault();event.stopPropagation();open(true);}else if(event.key==='Escape'&&!panel.hidden){event.preventDefault();event.stopPropagation();close();ball.focus();}},true);
 document.addEventListener('pointerdown',event=>{if(!panel.hidden&&!event.target.closest('#bookmark-ball,#bookmark-panel'))close();});$('thread').addEventListener('load',event=>{if(event.target instanceof HTMLImageElement)window.refreshUserBookmarkMarkers();},true);window.addEventListener('resize',position);new ResizeObserver(()=>{position();window.refreshUserBookmarkMarkers();}).observe(chat);position();window.refreshUserBookmarkMarkers();document.fonts.ready.then(window.refreshUserBookmarkMarkers);
})();
