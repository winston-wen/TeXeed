'use strict';
(function(){
 const canvas=$('bookmark-canvas'),ball=$('bookmark-ball'),panel=$('bookmark-panel'),search=$('bookmark-search'),order=$('bookmark-sort'),list=$('bookmark-list'),chat=$('chat'),dialog=$('bookmark-dialog'),name=$('bookmark-name');
 const orderOptions=$('bookmark-sort-options'),orderRows=[...orderOptions.querySelectorAll('[data-order]')];
 let pending=null,items=[],selected=-1,drag=null,citationScope=null;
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
  const positions=[],leftEdge=$('reader').getBoundingClientRect().left;
  for(const item of current().bookmarks||[]){
   const range=bookmarkRange(item),start=range?.startContainer;
   const block=(start?.nodeType===Node.ELEMENT_NODE?start:start?.parentElement)?.closest('.passage,.question');
   if(!block||!thread.contains(block))continue;
   const rect=[...range.getClientRects()].find(box=>box.width&&box.height);
   if(!rect)continue;
   const number=block.classList.contains('question')?block.querySelector(':scope>.turn-number')?.getBoundingClientRect():null;
   const besideOrdinal=number&&rect.top<number.bottom&&rect.bottom>number.top;
   const y=rect.top+(besideOrdinal?16:2);
   const bounds=block.getBoundingClientRect();
   const left=-Math.min(besideOrdinal?37:21,Math.max(0,bounds.left-leftEdge));
   positions.push({block,y,top:y-bounds.top,left});
  }
  let previous=-Infinity;
  for(const {block,y,top,left} of positions.sort((a,b)=>a.y-b.y)){
   const sameLine=y-previous<8;
   previous=y;
   if(sameLine)continue;
   const marker=document.createElement('span');
   marker.className='user-bookmark-marker';marker.setAttribute('aria-hidden','true');
   marker.style.cssText='top:'+top+'px;left:'+left+'px;right:auto;height:14px;opacity:1';
   marker.innerHTML='<svg viewBox="0 0 10 14" style="stroke-width:1.25" aria-hidden="true"><path d="M1 1H9V13L5 10 1 13Z"/></svg>';
   block.append(marker);markerElements.push(marker);
  }
 }
 window.refreshUserBookmarkMarkers=()=>{if(!markerFrame&&((current().bookmarks||[]).length||markerElements.length))markerFrame=requestAnimationFrame(drawUserBookmarkMarkers);};
 let ballOrigin=null;
 function position(){
  if(!active())return;
  const pos=current().bookmarkBall||state.bookmarkBall||{x:.98,y:.45};
  const maxX=Math.max(0,canvas.clientWidth-ball.offsetWidth),maxY=Math.max(0,canvas.getBoundingClientRect().height-ball.offsetHeight);
  if(canvas.clientWidth<ball.offsetWidth||canvas.clientHeight<ball.offsetHeight)return;
  const x=clamp(ballOrigin?.x??pos.x*maxX,0,maxX),y=clamp(ballOrigin?.y??pos.y*maxY,0,maxY);
  ballOrigin={x,y};
  ball.style.left=(3+x)+'px';
  ball.style.top=y+'px';
  placePanel();
 }
 let positionedConversation=null;
 window.refreshBookmarkShelf=()=>{
  const id=active()?current().id:null;
  if(id===positionedConversation)return;
  positionedConversation=id;
  ballOrigin=null;
  close();
  position();
 };
 function placePanel(){
  if(panel.hidden||!ballOrigin)return;
  const {width,height}=canvas.getBoundingClientRect(),box=panel.getBoundingClientRect();
  const left=ballOrigin.x-box.width-8;
  const right=Math.min(ballOrigin.x+ball.offsetWidth+8,Math.max(4,width-box.width-4));
  panel.style.left=Math.max(0,left>=4?left:right)+'px';
  panel.style.top=clamp(ballOrigin.y,0,Math.max(0,height-box.height))+'px';
 }
 function byDocument(a,b){const left=$(a.block),right=$(b.block);if(left&&right&&left!==right){const relation=left.compareDocumentPosition(right);if(relation&Node.DOCUMENT_POSITION_FOLLOWING)return -1;if(relation&Node.DOCUMENT_POSITION_PRECEDING)return 1;}const turns=current().turns,li=turns.findIndex(t=>t.id===a.turn),ri=turns.findIndex(t=>t.id===b.turn);return li-ri||(a.offset||0)-(b.offset||0);}
 function refresh(){
  const raw=search.value.trim().toLocaleLowerCase();
  const query=/^\[\d/.test(raw)?raw.slice(1).replace(/\]$/,''):raw;
  const numeric=/^\d/.test(query);
  items=(current().bookmarks||[]).filter(bookmark=>{
   if(!raw)return true;
   const label=bookmark.name.toLocaleLowerCase(),quote=(bookmark.description||bookmark.quote||'').toLocaleLowerCase();
   if(quote.includes(raw))return true;
   const plain=label.startsWith('[')?label.slice(1):label;
   return numeric?plain.startsWith(query):label.includes(raw);
  });
  items.sort(byDocument);
  if(current().bookmarkSort==='dictionary')items.sort((a,b)=>a.name.localeCompare(b.name,'zh',{sensitivity:'base'}));
  const row=(b,i)=>'<div class="bookmark-row"><button type="button" class="bookmark-target" data-bookmark="'+i+
    '" aria-selected="'+(selected===i)+'" title="'+esc(b.description||b.quote||b.name)+'">'+esc(b.name)+
    ((b.description||b.quote||'').trim()?'  '+esc(b.description||b.quote):'')+'</button><button class="bookmark-remove" type="button" data-remove-bookmark="'+
    esc(b.id)+'" aria-label="删除标签 '+esc(b.name)+'">×</button></div>';
  list.innerHTML=items.map(row).join('')||'<div class="bookmark-empty">没有匹配的书签</div>';
  const choice=current().bookmarkSort||'document';
  const picked=orderRows.find(row=>row.dataset.order===choice)||orderRows[0];
  order.querySelector('span').textContent=picked.textContent;
  orderRows.forEach(row=>row.setAttribute('aria-selected',String(row===picked)));
  placePanel();
 }
 function open(focus){
  if(!active())return;
  closeOrder();
  const prior=panel.hidden?null:items[selected];
  search.value='';selected=-1;panel.hidden=false;ball.setAttribute('aria-expanded','true');refresh();
  if(prior){
   const index=items.findIndex(item=>item.id===prior.id);
   if(index>=0)selectResult(index);
  }
  if(focus){search.focus();search.select();}
 }
 function close(){closeOrder();panel.hidden=true;ball.setAttribute('aria-expanded','false');}
 function closeOrder(focus=false){
  if(orderOptions.matches(':popover-open'))orderOptions.hidePopover();
  orderOptions.hidden=true;order.setAttribute('aria-expanded','false');
  if(focus)order.focus();
 }
 function openOrder(){
  orderOptions.hidden=false;order.setAttribute('aria-expanded','true');
  const box=order.getBoundingClientRect();
  orderOptions.style.left=Math.max(0,Math.min(innerWidth-120,box.left))+'px';
  orderOptions.style.top=(box.bottom+53.92<=innerHeight?box.bottom:Math.max(0,box.top-53.92))+'px';
  orderOptions.showPopover();
  (orderRows.find(row=>row.getAttribute('aria-selected')==='true')||orderRows[0]).focus();
 }
 function commitOrder(row){
  closeOrder(true);
  if(current().bookmarkSort!==row.dataset.order){
   current().bookmarkSort=row.dataset.order;selected=-1;persist();refresh();
  }
 }
 function listPage(){
  const height=list.querySelector('.bookmark-row')?.getBoundingClientRect().height||1;
  const count=Math.max(1,Math.floor(list.clientHeight/height));
  return {height,count,first:clamp(Math.round(list.scrollTop/height),0,Math.max(0,items.length-count))};
 }
 function selectResult(index,focus=false){
  selected=clamp(index,0,items.length-1);
  const rows=list.querySelectorAll('[data-bookmark]');
  rows.forEach((node,i)=>node.setAttribute('aria-selected',String(i===selected)));
  const {height,count,first}=listPage();
  if(selected<first)list.scrollTop=selected*height;
  if(selected>=first+count)list.scrollTop=(selected-count+1)*height;
  if(focus&&rows[selected]){
   rows[selected].focus({preventScroll:true});
   const body=panel.querySelector('.bookmark-body');
   if(body.scrollHeight>body.clientHeight){
    const box=body.getBoundingClientRect(),row=rows[selected].parentElement.getBoundingClientRect();
    body.scrollTop+=row.top<box.top?row.top-box.top:Math.max(0,row.bottom-box.bottom);
   }
  }
 }
 function destination(item){
  close();
  if(panel.contains(document.activeElement))document.activeElement.blur();
  const turn=current().turns.find(t=>t.id===item.turn);
  if(!turn)return status('书签所在轮次已不存在。');
  if(revealFoldedTurn(turn))renderTurns();
  let changed=false;
  const old=$(item.block),answer=old?.closest('.answer')||$(item.endBlock)?.closest('.answer');
  if(answer&&old){
   let stack=[];
   for(const p of answer.querySelectorAll(':scope>.passage')){
    const h=p.querySelector('h1,h2,h3,h4,h5,h6');
    if(h){const level=Number(h.tagName.slice(1));stack=stack.filter(x=>x.level<level);stack.push({level,id:p.id});}
    if(turn.sections&&(p===old||p.id===item.endBlock))changed=expandSections(turn,stack)||changed;
   }
  }
  if(changed)persist(current());
  renderTurns();
  queueReadingNavigation(()=>{
   const passage=readingAnchor(item.block);
   const heading=Number.isInteger(item.headingIndex);
   const anchor=item.scope==='media'?passage?.querySelectorAll('.math,img,table')[item.mediaIndex]:
    heading?passage?.querySelectorAll('h1,h2,h3,h4,h5,h6')[item.headingIndex]:$(item.target)||passage;
   if(!anchor){status('书签所在内容已不存在。');return;}
   scrollToReadingTarget(anchor,'start');
   const quote=heading||item.target||item.scope==='media'?null:bookmarkRange(item)?.getClientRects()[0];
   const viewport=$('reader'),target=quote||anchor.getBoundingClientRect();
   viewport.scrollTop+=target.top-viewport.getBoundingClientRect().top-24;
   if(item.kind==='user'&&item.quote&&!heading&&!item.target&&item.scope!=='media'&&!quote)
    status('标签原文已变化，已定位到所在段落。');
   saveReading();
  });
 }
 function bookmarkRangeText(range){const content=range.cloneContents();content.querySelectorAll('.heading-marker,.turn-number,.equation-number,.margin-notes,svg,.same-turn-link').forEach(node=>node.remove());return content.textContent;}
 function currentSelection(event){
  const selection=window.getSelection(),media=event.target.closest('.math,img,table');
  const range=selection?.rangeCount&&!selection.isCollapsed?selection.getRangeAt(0):null;
  if(!range&&event instanceof ReadingKeyboardContextEvent)return null;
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
 function unavailable(){
  const selection=window.getSelection();
  if(!running?.turn||!selection?.rangeCount||selection.isCollapsed)return '';
  const range=selection.getRangeAt(0),turn=$(running.turn.id);
  if(!turn)return '';
  if([...turn.querySelectorAll('.streaming-answer,.answer')].some(node=>range.intersectsNode(node)))return '回答生成结束后可添加标签。';
  const question=turn.querySelector('.question');
  if(!question||!range.intersectsNode(question))return '';
  if((running.turn.annotations||[]).length)return '带圈点的实时提问请在本轮结束后添加标签。';
  const pending='提问正在保存，请稍后添加标签。';
  try{
   const stored=conversationStorage.savedTurn(current().id,running.turn.id);
   if(!stored)return pending;
   if((stored.prompt??stored.question)!==(running.turn.prompt??running.turn.question))return '当前实时提问在本轮结束后可添加标签。';
  }catch{return pending;}
  return '';
 }
 function clippedCitationRange(scope,range){
  if(!range||range.collapsed||!range.intersectsNode(scope))return null;
  const clip=range.cloneRange();
  if(!scope.contains(range.startContainer))clip.setStart(scope,0);
  if(!scope.contains(range.endContainer))clip.setEnd(scope,scope.childNodes.length);
  return clip;
 }
 function citationRange(scope){
  const selection=getSelection();
  const range=clippedCitationRange(scope,selection?.rangeCount?selection.getRangeAt(0):null);
  if(!range||!scope.classList.contains('question'))return range;
  const extent=questionMenuExtent(scope);
  if(range.compareBoundaryPoints(Range.START_TO_START,extent)<0)range.setStart(extent.startContainer,extent.startOffset);
  if(range.compareBoundaryPoints(Range.END_TO_END,extent)>0)range.setEnd(extent.endContainer,extent.endOffset);
  return range.collapsed?null:range;
 }
 function questionMenuExtent(scope){
  const range=document.createRange();
  if(scope.classList.contains('question')){
   range.setStartBefore(scope.querySelector('.question-text'));
   range.setEndAfter(scope.querySelector('[data-question-citation]'));
  }else range.selectNodeContents(scope);
  return range;
 }
 function copyCitation(scope){
  const range=citationRange(scope);
  if(!range)return;
 if(!scope.matches('[data-question-citation]')){copy(serializeReadingClipboard(range.cloneContents()));return;}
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
 function showQuestionMenu(event,scope){
  event.preventDefault();
  if(running?.turn&&running.turn.id===scope.closest('.turn')?.id&&(running.turn.annotations||[]).length)scope=scope.closest('.question');
  closePopups();citationScope=scope;
  const range=citationRange(scope),quote=range&&bookmarkRangeText(range).trim();
  const reason=unavailable();
  pending=null;
  if(quote&&!reason){
   const block=scope.dataset.questionCitation?scope:scope.closest('.question');
   const prefix=range.cloneRange();prefix.selectNodeContents(block);prefix.setEnd(range.startContainer,range.startOffset);
   pending={turn:scope.closest('.turn').id,block:block.id,scope:'block',questionSegment:scope.dataset.questionCitation,
     quote,offset:bookmarkRangeText(prefix).length,offsetVersion:3};
  }
  $('copy-citation').disabled=!range;
  $('bookmark-citation').disabled=!pending;
  $('bookmark-citation').title=reason;
  showContextAt($('question-citation-menu'),event.clientX,event.clientY,event instanceof ReadingKeyboardContextEvent);
 }
 $('thread').addEventListener('contextmenu',event=>{
  const scope=event.target.closest('[data-question-citation],.question-text');
  if(scope)showQuestionMenu(event,scope);
 });
 $('select-citations').onclick=()=>{
  if(!citationScope?.isConnected)return;
  const selection=getSelection();
  selection.removeAllRanges();selection.addRange(questionMenuExtent(citationScope));
  closePopups();
 };
 $('copy-citation').onclick=()=>{if(citationScope?.isConnected)copyCitation(citationScope);closePopups();};
 $('thread').addEventListener('contextmenu',event=>{if(event.target.closest('.turn-footer,[data-question-citation],.question-text'))return;const quote=window.getSelection()?.toString().trim(),inside=event.target.closest('.turn'),turn=current().turns.find(item=>item.id===inside?.id);const reason=unavailable()||(event.target.closest('.answer')&&!canReferenceTurn(turn)?'回答生成结束后可添加标签。':'');pending=reason?null:currentSelection(event);const button=$('bookmark-selection');button.disabled=!pending?.quote;button.title=reason;if(!event.target.closest('.answer')&&inside&&quote){event.preventDefault();context={quote,selected:true};closePopups();showContextAt($('answer-menu'),event.clientX,event.clientY);$('annotate').disabled=true;$('copy-selection').disabled=false;$('copy-answer').disabled=true;}else{$('copy-answer').disabled=false;}});
 function nameBookmark(){if(!pending?.quote)return;closePopups();name.value=[...pending.quote.trim()].slice(0,40).join('');dialog.showModal();name.focus();name.select();}
 $('bookmark-selection').onclick=nameBookmark;
 $('bookmark-citation').onclick=nameBookmark;
 $('bookmark-cancel').onclick=()=>dialog.close();$('bookmark-form').onsubmit=event=>{event.preventDefault();const label=name.value.trim();if(!label||!pending)return;current().bookmarks||=[];current().bookmarks.push({...pending,id:crypto.randomUUID(),name:label});persist();dialog.close();pending=null;window.refreshUserBookmarkMarkers();};
 ball.addEventListener('pointerdown',event=>{if(event.button!==0)return;event.preventDefault();drag={id:event.pointerId,x:event.clientX,y:event.clientY,left:parseFloat(ball.style.left)-3,top:parseFloat(ball.style.top),moved:false};ball.setPointerCapture(event.pointerId);});
 ball.addEventListener('pointermove',event=>{
  if(!drag||drag.id!==event.pointerId)return;
  const dx=event.clientX-drag.x,dy=event.clientY-drag.y;
  if(Math.abs(dx)>=4||Math.abs(dy)>=4)drag.moved=true;
  if(!drag.moved)return;
  close();
  const maxX=Math.max(0,canvas.clientWidth-ball.offsetWidth),maxY=Math.max(0,canvas.getBoundingClientRect().height-ball.offsetHeight);
  ballOrigin=null;
  current().bookmarkBall={x:maxX?clamp(drag.left+dx,0,maxX)/maxX:0,y:maxY?clamp(drag.top+dy,0,maxY)/maxY:0};
  position();
 });
 function toggle(){if(panel.hidden)open(false);else close();}
 ball.addEventListener('pointerup',event=>{if(!drag||drag.id!==event.pointerId)return;const moved=drag.moved;drag=null;if(moved)persist();else toggle();});
 ball.addEventListener('pointercancel',()=>{drag=null;});
 ball.addEventListener('click',event=>{if(event.detail===0)toggle();});
 search.addEventListener('paste',event=>{
  if(!event.clipboardData)return;
  const text=event.clipboardData.getData('text/plain');
  if(!text)return;
  event.preventDefault();
  search.setRangeText(text.split(/[\r\n]/,1)[0],search.selectionStart,search.selectionEnd,'select');
  search.dispatchEvent(new Event('input',{bubbles:true}));
 });
 search.addEventListener('input',()=>{selected=-1;refresh();});
 search.addEventListener('keydown',event=>{
  if(event.isComposing)return;
  if(event.key==='PageUp'||event.key==='PageDown'){
   const edge=event.key==='PageUp'?0:search.value.length;
   search.setSelectionRange(edge,edge);event.preventDefault();return;
  }
  if(!items.length)return;
  if(event.key==='ArrowDown'||event.key==='ArrowUp'){
   const down=event.key==='ArrowDown';
   selectResult(selected<0?(down?0:items.length-1):selected+(down?1:-1));
  }else if(event.key==='Enter')destination(items[Math.max(0,selected)]);
  else if(event.key==='Tab'){
   const prior=items[selected];
   search.value=items[Math.max(0,selected)].name;
   search.setSelectionRange(search.value.length,search.value.length);
   selected=-1;refresh();
   if(prior)selectResult(items.indexOf(prior));
  }else return;
  event.preventDefault();
 });
 list.addEventListener('wheel',event=>{
  if(!items.length||event.ctrlKey||event.deltaMode!==WheelEvent.DOM_DELTA_LINE)return;
  const {height,count,first}=listPage();
  if(items.length<=count)return;
  event.preventDefault();
  list.scrollTop=clamp(first+3*Math.sign(event.deltaY),0,items.length-count)*height;
 },{passive:false});
 list.addEventListener('keydown',event=>{
  const remove=event.target.closest('[data-remove-bookmark]');
  if(remove&&event.key==='Enter'&&items[selected]&&!event.altKey&&!event.ctrlKey&&!event.metaKey&&!event.shiftKey){
   event.preventDefault();if(!event.repeat)destination(items[selected]);return;
  }
  if(remove&&event.key==='Tab'&&!event.altKey&&!event.ctrlKey&&!event.metaKey){
   event.preventDefault();
   (event.shiftKey?remove.parentElement.querySelector('[data-bookmark]'):$('reader')).focus({preventScroll:true});return;
  }
  const row=event.target.closest('[data-bookmark]');
  if(!row)return;
  const index=Number(row.dataset.bookmark),{height,count,first}=listPage();
  const last=first+count-1;
  let next=index;
  switch(event.key){
   case 'ArrowUp': next--;break;
   case 'ArrowDown': next++;break;
   case 'Home': next=0;break;
   case 'End': next=items.length-1;break;
   case 'PageUp': next=index>first?first:first-count;break;
   case 'PageDown':
    next=index<last?last:last+count;
    if(index>=last)list.scrollTop=(first+count)*height;
    break;
   case 'Tab':
    if(!event.shiftKey)return;
    event.preventDefault();order.focus();return;
   default:return;
  }
  event.preventDefault();selectResult(next,true);
 });
 list.addEventListener('click',event=>{const remove=event.target.closest('[data-remove-bookmark]'),target=!remove&&event.target.closest('.bookmark-row')?.querySelector('[data-bookmark]');if(target){const item=items[Number(target.dataset.bookmark)];if(item)destination(item);}else if(remove){
   const index=items.findIndex(b=>b.id===remove.dataset.removeBookmark);
   current().bookmarks=(current().bookmarks||[]).filter(b=>b.id!==remove.dataset.removeBookmark);
   selected=-1;persist();refresh();window.refreshUserBookmarkMarkers();
   if(items.length)selectResult(Math.min(index,items.length-1),true);else search.focus();
  }});
 order.addEventListener('keydown',event=>{
  if(event.key!=='Tab'||event.altKey||event.ctrlKey||event.metaKey||!orderOptions.hidden)return;
  if(!event.shiftKey&&items.length){event.preventDefault();selectResult(Math.max(0,selected),true);return;}
  if(event.shiftKey||!items.length){
   event.preventDefault();(event.shiftKey?search:$('reader')).focus({preventScroll:true});
  }
 });
 order.addEventListener('click',()=>{if(orderOptions.hidden)openOrder();else closeOrder(true);});
 orderOptions.addEventListener('click',event=>{const row=event.target.closest('[data-order]');if(row)commitOrder(row);});
 order.parentElement.addEventListener('keydown',event=>{
  if(event.ctrlKey||event.metaKey)return;
  const selectedRow=orderRows.findIndex(row=>row.getAttribute('aria-selected')==='true');
  const index=orderOptions.hidden?selectedRow:orderRows.indexOf(document.activeElement);
  const toggle=event.key==='F4'||event.altKey&&(event.key==='ArrowUp'||event.key==='ArrowDown');
  if(toggle){if(orderOptions.hidden)openOrder();else commitOrder(orderRows[index]);}
  else if(event.key==='Enter'||event.key===' '){
   if(!orderOptions.hidden&&event.key==='Enter')commitOrder(orderRows[index]);
  }else if(event.key==='Tab'&&!orderOptions.hidden){
   orderRows[(index+(event.shiftKey?-1:1)+orderRows.length)%orderRows.length].focus();
  }else{
   const direction={ArrowUp:-1,ArrowDown:1,PageUp:-1,PageDown:1,Home:-Infinity,End:Infinity}[event.key];
   if(direction===undefined||orderOptions.hidden&&event.key.startsWith('Page'))return;
   const row=orderRows[clamp(index+direction,0,orderRows.length-1)];
   if(orderOptions.hidden)commitOrder(row);else row.focus();
  }
  event.preventDefault();
 });
 document.addEventListener('keydown',event=>{if((event.ctrlKey||event.metaKey)&&!event.altKey&&!event.shiftKey&&event.key.toLowerCase()==='g'&&active()){event.preventDefault();event.stopPropagation();open(true);}else if(event.key==='Escape'&&!panel.hidden&&chat.contains(event.target)){event.preventDefault();event.stopPropagation();close();ball.focus();}},true);
 document.addEventListener('pointerdown',event=>{
  if(!orderOptions.hidden&&!order.parentElement.contains(event.target))closeOrder();
  if(!panel.hidden&&chat.contains(event.target)&&!event.target.closest('#bookmark-ball,#bookmark-panel')){
   if(panel.contains(document.activeElement))document.activeElement.blur();
   close();
  }
 },true);
 $('thread').addEventListener('load',event=>{if(event.target instanceof HTMLImageElement)window.refreshUserBookmarkMarkers();},true);window.addEventListener('resize',position);new ResizeObserver(()=>{position();window.refreshUserBookmarkMarkers();}).observe(chat);window.refreshBookmarkShelf();window.refreshUserBookmarkMarkers();document.fonts.ready.then(window.refreshUserBookmarkMarkers);
})();
