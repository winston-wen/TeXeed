/* Markdown/TeX rendering for questions and saved previews. */
(function(root){
 'use strict';
 const escape=text=>String(text).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
 const code=(source,display)=>display?'<pre class="render-fallback"><code>'+escape(source)+'</code></pre>':'<code class="render-fallback">'+escape(source)+'</code>';
 const compile=(tex,display=false)=>root.katex.renderToString(tex,{displayMode:display,throwOnError:true,trust:false,strict:'ignore',maxExpand:1000,maxSize:20,macros:{}});
 function math(tex,display,raw,closed=true){
  try{
   if(!closed)throw new Error('Unclosed math delimiter');
   return compile(display?tex.replace(/\\label\{[^{}]+\}/g,''):tex,display);
  }catch{return code(raw,display);}
 }
 function closing(source,delimiter,start){
  for(let i=source.indexOf(delimiter,start);i>=0;i=source.indexOf(delimiter,i+delimiter.length)){
   let slashes=0;for(let j=i-1;j>=0&&source[j]==='\\';j--)slashes++;
   if(slashes%2===0)return i;
  }return -1;
 }
 let md;
 try{
  md=root.markdownit({html:false,linkify:false,breaks:false});
  // Apply CJK-friendly flanking rules during tokenization, keeping code and TeX opaque.
  const BaseInlineState=md.inline.State;
  const cjk=/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}\u3000-\u303f\ufe30-\ufe4f\uff01-\uffef]/u;
  const cjkNeighbor=char=>!!char&&cjk.test(char)&&!/\p{Emoji_Presentation}/u.test(char);
  md.inline.State=class extends BaseInlineState{
   scanDelims(start,canSplitWord){
    const result=super.scanDelims(start,canSplitWord);
    if(!canSplitWord)return result;
    const previous=start>1&&/[\uDC00-\uDFFF]/.test(this.src[start-1])?start-2:start-1;
    const before=previous<0?'':String.fromCodePoint(this.src.codePointAt(previous));
    const after=String.fromCodePoint(this.src.codePointAt(start+result.length)||0x20);
    if(cjkNeighbor(before)||cjkNeighbor(after)){
     if(after&&!md.utils.isWhiteSpace(after.codePointAt(0)))result.can_open=true;
     if(before&&!md.utils.isWhiteSpace(before.codePointAt(0)))result.can_close=true;
    }
    // Recover a common AI typo only for paired strong markers and CJK punctuation.
    if(this.src.charCodeAt(start)===42&&result.length===2){
     if(this.env.revision&&after===' '&&/\S/u.test(this.src[start+3]||'')&&this.src[start+3]!=='*')result.can_open=true;
     this._strongOpeners??=new WeakMap();
     const open=this._strongOpeners.get(this.delimiters);
     if(open!==undefined&&!result.can_close&&before===' '){
      const content=this.src.slice(open+2,start);
      if(!content.includes('**')&&!/[\r\n]/.test(content)&&/[：；，。！？、）】》」』] $/u.test(content))result.can_close=true;
     }
     if(open!==undefined&&result.can_close)this._strongOpeners.delete(this.delimiters);
     else if(result.can_open)this._strongOpeners.set(this.delimiters,start);
    }
    return result;
   }
  };
  // WPF presents Markdig's extra emphasis delimiters as strike, italic
  // or coloured emphasis. Use the inline parser's own pairing and nesting;
  // opaque code, escaped punctuation and TeX tokens are already protected.
  const extras=new Map([[126,{unit:1,tag:'s'}],[94,{unit:1,tag:'em'}],[43,{unit:2,tag:'strong'}],[61,{unit:2,tag:'strong'}]]);
  md.inline.ruler.at('strikethrough',(state,silent)=>{
   const mark=state.src.charCodeAt(state.pos),spec=extras.get(mark);
   if(silent||!spec)return false;
   const scan=state.scanDelims(state.pos,true),length=scan.length;
   if(length<spec.unit)return false;
   const char=String.fromCharCode(mark),extra=length%spec.unit,after=scan.can_close&&!scan.can_open;
   if(extra&&!after)state.push('text','',0).content=char;
   for(let i=0;i<length-extra;i+=spec.unit){
    state.push('text','',0).content=char.repeat(spec.unit);
    state.delimiters.push({marker:mark,length:0,token:state.tokens.length-1,end:-1,open:scan.can_open,close:scan.can_close});
   }
   if(extra&&after)state.push('text','',0).content=char;
   state.pos+=length;return true;
  });
  md.inline.ruler2.at('strikethrough',state=>{
   for(const delimiters of [state.delimiters,...state.tokens_meta.flatMap(t=>t?.delimiters?[t.delimiters]:[])]){
    const skip=new Set();
    for(const [i,left] of delimiters.entries()){
     const spec=extras.get(left.marker),right=delimiters[left.end];
     if(!spec||!right||skip.has(i))continue;
     const begin=state.tokens[left.token],end=state.tokens[right.token];
     Object.assign(begin,{type:spec.tag+'_open',tag:spec.tag,nesting:1,markup:begin.content,content:''});
     Object.assign(end,{type:spec.tag+'_close',tag:spec.tag,nesting:-1,markup:end.content,content:''});
     // Adjacent equal pairs (such as ~~) draw one continuous decoration.
     for(let j=i+1; j<left.end; j++){
      const next=delimiters[j],close=delimiters[next.end],distance=j-i;
      if(next.marker!==left.marker||!close||next.token!==left.token+distance||close.token!==right.token-distance)break;
      state.tokens[next.token].content='';state.tokens[close.token].content='';skip.add(j);
     }
    }
   }
  });
  const softBreak=md.renderer.rules.softbreak,hardBreak=md.renderer.rules.hardbreak;
  md.core.ruler.after('inline','reading_list_breaks',state=>{
   if(!state.env.answerReading)return;
   let depth=0;
   for(const block of state.tokens){
    if(block.type==='list_item_open')depth++;
    else if(block.type==='list_item_close')depth--;
    else if(depth&&block.type==='inline')for(const token of block.children)
     if(token.type==='softbreak'||token.type==='hardbreak')token.meta={listBreak:true};
   }
  });
  md.core.ruler.before('text_join','reading_lexical',state=>{
   if(!state.env.answerReading)return;
   for(const block of state.tokens){
    if(block.type!=='inline')continue;
    const links=[];
    for(const token of block.children){
     if(token.type==='text_special'&&token.info==='entity'){
      // WPF renders ordinary Runs but has no visual for HtmlEntityInline.
      token.content='';
     }else if(token.type==='text'){
      // An unresolved full reference keeps its literal tail, not the
      // LinkDelimiterInline that attempted to open it.
      token.content=token.content.replace(/\[([^\[\]\n]+\]\[[^\[\]\n]*\])/gu,'$1');
      if(links.at(-1)===true&&/^https?:\/\/\S+$/iu.test(token.content))token.type='reading_url';
     }else if(token.type==='link_open'){
      const href=token.attrGet('href')||'',active=/^(?:#|https?:\/\/|mailto:)/iu.test(href);
      links.push(active);
      if(!active)token.meta={...token.meta,plainLink:true};
      else if(!href.startsWith('#'))token.attrSet('title',href);
     }else if(token.type==='link_close'&&links.pop()===false)token.meta={...token.meta,plainLink:true};
    }
   }
  });
  md.renderer.rules.softbreak=(tokens,i,options,env,self)=>
   tokens[i].meta?.listBreak?'<br>\n':env.answerReading?'<br data-reading-line-break>':softBreak(tokens,i,options,env,self);
  md.renderer.rules.hardbreak=(tokens,i,options,env,self)=>
   env.answerReading&&!tokens[i].meta?.listBreak?'<br data-reading-line-break>':hardBreak(tokens,i,options,env,self);
  // WPF can divide bare URLs after the scheme or a path separator. Keep
  // those positions selectable without adding any character to the source.
  md.renderer.rules.reading_url=(tokens,i)=>escape(tokens[i].content)
   .replace(/https?:\/\/|\//giu,part=>part+'<wbr>');
  const renderImage=md.renderer.rules.image;
  md.renderer.rules.image=(tokens,i,options,env,self)=>{
   const token=tokens[i];
   if(/^data:/i.test(token.attrGet('src')||''))return '[图片] '+escape(self.renderInlineAsText(token.children||[],options,env));
   token.attrJoin('class','zoomable-image');token.attrSet('tabindex','0');token.attrSet('role','button');token.attrSet('aria-haspopup','dialog');token.attrSet('loading','lazy');token.attrSet('decoding','async');token.attrSet('referrerpolicy','no-referrer');
   return renderImage(tokens,i,options,env,self);
  };
  md.renderer.rules.table_open=()=>'<div class="table-wrap" tabindex="0" role="region" aria-label="可横向滚动的表格"><table>\n';
  md.renderer.rules.table_close=()=>'</table></div>\n';
  const openLink=md.renderer.rules.link_open,closeLink=md.renderer.rules.link_close;
  md.renderer.rules.link_open=(tokens,i,options,env,self)=>env.noLinks||tokens[i].meta?.plainLink?'<span>':openLink?openLink(tokens,i,options,env,self):self.renderToken(tokens,i,options);
  md.renderer.rules.link_close=(tokens,i,options,env,self)=>env.noLinks||tokens[i].meta?.plainLink?'</span>':closeLink?closeLink(tokens,i,options,env,self):self.renderToken(tokens,i,options);
  md.inline.ruler.before('escape','tex_inline',(state,silent)=>{
   const start=state.pos,tail=state.src.slice(start);
   const left=tail.startsWith('\\(')?'\\(':tail.startsWith('\\[')?'\\[':tail.startsWith('$$')?'$$':tail.startsWith('$')?'$':null;
   if(!left)return false;
   const endDelimiter=left==='\\('? '\\)':left==='\\['?'\\]':left;
   let end=closing(state.src,endDelimiter,start+left.length),closed=end>=0;
   if(left==='$'&&closed&&state.src.slice(start,end).includes('\n'))closed=false;
   if(!closed){end=state.src.indexOf('\n',start);if(end<0)end=state.src.length;}
   const next=end+(closed?endDelimiter.length:0);
   if(!silent){const token=state.push('tex_inline','',0);token.content=state.src.slice(start+left.length,end);token.meta={display:left==='$$'||left==='\\[',raw:state.src.slice(start,next),closed};}
   state.pos=next;return true;
  });
  md.renderer.rules.tex_inline=(tokens,i)=>{const t=tokens[i];return math(t.content,t.meta.display,t.meta.raw,t.meta.closed);};
  md.block.ruler.before('fence','tex_block',(state,start,end,silent)=>{
   const offset=state.bMarks[start]+state.tShift[start],first=state.src.slice(offset,state.eMarks[start]);
   if(state.sCount[start]-state.blkIndent>=4)return false;
   const left=first.startsWith('$$')?'$$':first.startsWith('\\[')?'\\[':null;if(!left)return false;
   const right=left==='$$'?'$$':'\\]';
   let last=start,content=first.slice(left.length),at=closing(content,right,0);
   while(at<0&&last+1<end){last++;content+='\n'+state.src.slice(state.bMarks[last]+state.tShift[last],state.eMarks[last]);at=closing(content,right,0);}
   if(at>=0&&content.slice(at+right.length).trim())return false;
   if(silent)return true;
   const token=state.push('tex_block','',0);token.block=true;token.map=[start,last+1];token.content=at<0?content:content.slice(0,at);token.meta={closed:at>=0,raw:left+content};state.line=last+1;return true;
  },{alt:['paragraph','reference','blockquote','list']});
  md.renderer.rules.tex_block=(tokens,i)=>{const t=tokens[i];return '<div class="rich-equation">'+math(t.content,true,t.meta.raw,t.meta.closed)+'</div>\n';};
 }catch{md=null;}
 // Use the reading parser's delimiter pairs while keeping caret positions in the original source.
 root.revisionEmphasisMarks=function(source){
  if(!md)return [];
  const state=new md.inline.State(source,md,{revision:true},[]),groups=[];
  const scan=state.scanDelims;
  state.scanDelims=function(start,canSplitWord){
   const run=scan.call(this,start,canSplitWord);
   if(this.src[start]==='*'||this.src[start]==='_')groups.push({start,length:run.length,list:this.delimiters,first:this.delimiters.length});
   return run;
  };
  md.inline.tokenize(state);
  // Each delimiter owns a token before Markdown pairs the runs and joins plain text.
  // Keep those token objects so nested links, escapes and code use the parser's own decisions.
  const positioned=[];
  for(const {start,length,list,first} of groups)for(let i=0;i<length;i++)
   positioned.push({at:start+i,token:state.tokens[list[first+i].token]});
  for(const rule of md.inline.ruler2.getRules(''))rule(state);
  const marks=[];
  for(const {at,token} of positioned)if(token.tag==='strong'||token.tag==='em'){
   // A paired strong run keeps the inner opening star and the inner closing star.
   const open=token.nesting===1,size=token.markup.length;
   marks.push({at:open?at-size+1:at,size,open,tag:token.tag});
  }
  if(source.includes('** ')&&/[\r\n]/.test(source)){
   const stack=[],acrossBreaks=new Set();
   for(const mark of marks){
    if(mark.open){stack.push(mark);continue;}
    const opening=stack.pop();
    if(opening.tag==='strong'&&source[opening.at+2]===' '&&/[\r\n]/.test(source.slice(opening.at,mark.at))){
     acrossBreaks.add(opening);acrossBreaks.add(mark);
    }
   }
   return marks.filter(mark=>!acrossBreaks.has(mark));
  }
  return marks;
 };
 root.revisionFormulaSpans=function(source){
  if(!source.includes('$')&&!source.includes('\\(')&&!source.includes('\\['))return [];
  const spans=[];
  const openings=/(?<!\\)(?:\\\\)*(\\\(|\\\[|\$\$|\$)/g;
  for(let match;(match=openings.exec(source));){
   const left=match[1],start=openings.lastIndex-left.length;
   const right=left==='\\('? '\\)':left==='\\['?'\\]':left;
   const body=start+left.length,close=closing(source,right,body),display=left==='$$'||left==='\\[';
   const lineEnd=source.indexOf('\n',start),limit=lineEnd<0?source.length:lineEnd;
   const closed=close>=0&&(display||close<=limit),end=closed?close+right.length:limit;
   const tex=source.slice(body,closed?close:end);
   openings.lastIndex=end;
   if(left==='$'&&!closed&&(/^\s/.test(tex)||/^\d+(?:[.,]\d+)*(?:\s.*)?$/.test(tex)))continue;
   spans.push({raw:source.slice(start,end),tex,display,closed,start,end,left,right});
  }
  return spans;
 };
 root.compileRevisionFormula=compile;
 root.renderRichText=function(source,inline=false,noLinks=false,answerReading=false,references=undefined){
  source=String(source??'');
  if(!md)return code(source,!inline);
  const linkify=md.options.linkify,env={noLinks,answerReading,references};
  try{
   if(answerReading&&/https?:\/\/|\bwww\./iu.test(source))md.options.linkify=true;
   return inline?md.renderInline(source,env):md.render(source,env);
  }
  catch{return code(source,!inline);}
  finally{md.options.linkify=linkify;}
 };
 function answerParts(source,protectCode=true){
  const tokens=[];let marker='@@M';while(source.includes(marker))marker+='@';
  const placeholder=index=>marker+index+'@@',singleToken=new RegExp('^'+marker+'(\\d+)@@$'),allTokens=new RegExp(marker+'(\\d+)@@','g');
  if(protectCode){
   const stashCode=(raw,block)=>{tokens.push({raw,block});return (block?'\n\n':'')+placeholder(tokens.length-1)+(block?'\n\n':'');};
   const starts=[0,...[...source.matchAll(/\n/g)].map(match=>match.index+1)];
   for(const token of (md?md.parse(source,{}):[]).filter(token=>token.type==='fence'||token.type==='code_block').reverse()){
    const start=starts[token.map[0]],end=starts[token.map[1]]??source.length;
    source=source.slice(0,start)+stashCode(source.slice(start,end),true)+source.slice(end);
   }
   source=source.replace(/(`+)([\s\S]*?)\1(?!`)/g,raw=>stashCode(raw,false));
  }
  source=source.replace(/\\\[([\s\S]*?)\\\]|\\\(([\s\S]*?)\\\)|\$\$([\s\S]*?)\$\$|\$([^$\n]+)\$/g,(raw,...groups)=>{
   const tex=groups.slice(0,4).find(value=>value!==undefined).trim(),display=groups[0]!==undefined||groups[2]!==undefined;
   tokens.push({raw,tex,display});
   return (display?'\n\n':'')+placeholder(tokens.length-1)+(display?'\n\n':'');
  });
  const prepared=source.trim();
  return {blocks:prepared.split(/\n\s*\n/),prepared,tokens,singleToken,allTokens};
 }
 function answerPassageLineStarts(prepared){
  const starts=[0],offsets=[0];
  for(const line of prepared.matchAll(/\n/g))offsets.push(line.index+1);
  for(const split of prepared.matchAll(/\n\s*\n/g)){
   const at=split.index+split[0].length;
   let lo=0,hi=offsets.length;
   while(lo<hi){const mid=(lo+hi)>>1;if(offsets[mid]<at)lo=mid+1;else hi=mid;}
   starts.push(lo);
  }
  return starts;
 }
 function sourcePassage(starts,line){
  let lo=0,hi=starts.length;
  while(lo+1<hi){const mid=(lo+hi)>>1;if(starts[mid]<=line)lo=mid;else hi=mid;}
  return lo;
 }
 function answerRuleTree(prepared){
  const parsed=md.parse(prepared,{});
  const shallow=parsed.filter(token=>token.type==='hr').map(token=>token.map[0]);
  if(!shallow.length)return parsed;
  const lines=prepared.split('\n');let changed=false;
  for(const index of shallow){
   // Markdig gives front-of-line thematic rules with up to three spaces
   // priority over a list continuation. Deeper lines stay with the item.
   if(/^ {1,3}[-*_]/u.test(lines[index])){
    lines[index]=lines[index].trimStart();changed=true;
   }
  }
  return changed?md.parse(lines.join('\n'),{}):parsed;
 }
 // A saved passage keeps its ID even when a loose list owns more than
 // one passage. Read the full token tree to recover each passage's layout owner.
 root.answerListProjection=function(source){
  if(!md||!/^[\t >]*(?:[-+*]|\d{1,9}[.)])[\t ]/mu.test(source))return null;
  const {prepared}=answerParts(source),starts=answerPassageLineStarts(prepared);
  const passage=line=>sourcePassage(starts,line);
  const groups=[],open=[],items=[],own=[],leading=[],joins=[];
  for(const token of answerRuleTree(prepared)){
   if(/^(bullet|ordered)_list_open$/.test(token.type)){
    const group={index:groups.length,parent:open.at(-1),start:token.type==='ordered_list_open'?Math.max(1,Number(token.attrGet('start')||1)):null,items:[]};
    groups.push(group);open.push(group);
   }else if(/^(bullet|ordered)_list_close$/.test(token.type))open.pop();
   else if(token.type==='list_item_open'){
    const group=open.at(-1),index=passage(token.map[0]),prior=group.items.at(-1);
    const item={group,index,line:token.map[0],number:group.start===null?null:group.start+group.items.length};
    if(prior&&prior.index!==index){
     if(starts[index]===item.line)joins.push(index-1);
     else {
      const continued=leading.findLast(rule=>rule.index===index&&rule.kind==='p'&&rule.group===group);
      if(continued)continued.beforeSibling=true;
     }
    }
    group.items.push(item);items.push(item);own.push(item);
   }else if(token.type==='list_item_close')own.pop();
   else if(own.length&&(/^(paragraph|blockquote)_open$/.test(token.type)||token.type==='hr')){
    const line=token.map[0],index=passage(line),item=own.at(-1);
    if(line!==item.line&&starts[index]===line)leading.push({index,kind:token.tag,group:item.group});
   }
  }
  if(!items.length)return null;
  for(const group of groups){
   const last=group.items.at(-1)?.number,level=27+(last===null||last===undefined?0:9*(String(last).length-1));
   group.leading=(group.parent?.leading||0)+level;
   group.root=group.parent?.root??group.index;
  }
  return {
   items:items.map(({number,group})=>({number,leading:group.leading,root:group.root})),
   leading:leading.map(({index,kind,group,beforeSibling})=>({index,kind,leading:group.leading,root:group.root,beforeSibling})),
   joins
  };
 };
 root.answerSourceBlocks=function(source,protectCode=true){
  const {blocks,tokens,allTokens}=answerParts(source,protectCode);
  return blocks.map(block=>block.replace(allTokens,(_,index)=>tokens[index].raw));
 };
 // Markdown-it identifies tables even when the header shares a passage with preceding prose.
 root.answerPipeTables=function(source){
  if(!md||!source.includes('|')||!source.includes('\n'))return [];
  const {blocks,tokens,allTokens}=answerParts(source);
  return blocks.flatMap(block=>{
    const lines=block.split(/\r?\n/);
    return md.parse(block,{}).filter(t=>t.type==='table_open').map(t=>
      lines.slice(...t.map).join('\n').replace(allTokens,(_,i)=>tokens[i].raw));
  });
 };
 // markdown-it sizes a pipe table from its header; the native reader uses its widest row.
 // Widen the rendering input only. TeX and code are already single placeholders here.
 function widenTableHeaders(block){
   if(!md||!block.includes('|')||!block.includes('\n'))return block;
   const lines=block.split(/\r?\n/);
   function width(line){
     const cells=line.trim().split(/(?<!\\)\|/);
     if(cells[0]==='')cells.shift();
     if(cells.at(-1)==='')cells.pop();
     return cells.length;
   }
   for(const token of md.parse(block,{})){
     if(token.type!=='table_open')continue;
     const [header,end]=token.map,columns=width(lines[header]);
     let widest=columns;
     for(let i=header+2;i<end;i++)widest=Math.max(widest,width(lines[i]));
     if(widest===columns)continue;
     for(const i of [header,header+1]){
       const line=lines[i].trimEnd(),closing=/(?<!\\)\|$/.test(line)?'':' |';
       lines[i]=line+closing+(i===header?'   |':' --- |').repeat(widest-columns);
     }
   }
   return lines.join('\n');
 }
 // Keep the cached renderer's passage boundaries while correcting heading levels.
 root.restoreAnswerHeadings=function(markup,source){
  const runtimeMarkup=/<\/(?:h[1-6]|p|pre|ul|ol|blockquote|div)>\r?\n<\/div>/.test(markup),{blocks}=answerParts(source,runtimeMarkup);
  return markup.replace(/(<section\b[^>]*\bdata-block="[^"]+-p(\d+)"[^>]*><div class="passage-body">\s*)<h([1-6])(\b[^>]*)>([\s\S]*?)<\/h\3>/g,(original,prefix,index,oldLevel,attributes,body)=>{
   const heading=/^ {0,3}(#{1,6})(?:[ \t]+|$)/.exec(blocks[index]||'');if(!heading)return original;
   const level=heading[1].length;return prefix+'<h'+level+attributes+'>'+body+'</h'+level+'>';
  });
 };
 function answerTokenHtml(token){
  if(token.tex===undefined)return root.renderRichText(token.raw,!token.block);
  const body=token.display?token.tex.replace(/\\(?:tag\*?|label)\{[^{}]+\}/g,'').trim():token.tex;
  return '<span class="math" data-tex="'+escape(token.tex)+'" data-display="'+token.display+'" role="math" aria-label="'+escape(body)+'">'+math(body,token.display,token.raw,token.closed!==false)+'</span>';
 }
 root.renderRevisionFormula=answerTokenHtml;
 // Rebuild only the obsolete 0.5.20 placeholders from the original Markdown.
 // Patching the saved passage in place preserves anchors in older sessions.
 root.restoreCachedFormulaMarkup=function(markup,source){
  const inline=new Map(answerParts(source).tokens.filter(token=>token.tex!==undefined&&!token.display).map(token=>[token.tex,token]));
  return markup.replace(/<span data-inline-number="([^"]*)">[^<]*<\/span>/g,(saved,tex)=>{
   const token=inline.get(tex);
   return token?answerTokenHtml(token):saved;
  });
 };
 root.answerHasContainers=source=>/^ {0,3}:{3,}[ \t]*[^:\s]/mu.test(source||'');
 function answerContainerNodes(source){
  const root={children:[]},stack=[root];
  let offset=0;
  for(const line of source.split('\n')){
   const end=offset+line.length+(offset+line.length<source.length?1:0);
   const fence=/^ {0,3}(:{3,})(?:[ \t]*([^\s:]+)(?:[ \t]+.*)?)?[ \t]*\r?$/u.exec(line);
   const parent=stack.at(-1);
   if(fence?.[2]){
    const node={kind:fence[2],width:fence[1].length,start:offset,body:end,end:source.length,children:[]};
    parent.children.push(node);stack.push(node);
   }else if(fence&&stack.length>1&&fence[1].length>=parent.width){
    parent.close=offset;parent.end=end;stack.pop();
   }
   offset=end;
  }
  return root.children;
 }
 // Keep saved passage IDs stable when a bundled sample has been replaced.
 root.renderSavedAnswer=function(source,prefix){
  const {blocks,prepared,tokens,singleToken,allTokens}=answerParts(source);
  let references;
  if(md&&/^\s{0,3}\[[^\]\n]+\]:/mu.test(prepared)){
   const resolved={};md.parse(prepared,resolved);references=resolved.references;
  }
  const lexical=/\\[!"#$%&'()*+,.:;<=>?@[\]\\^_`{|}~\n-]|&(?:#\w+|\w+);|\]\[|[ \t]\n/u.test(prepared);
  // A thematic rule recognized inside a full ListItem can otherwise be
  // misparsed as indented code when a saved passage begins on that line.
  if(md&&/^(?: {4,}|\t)[-*_]/mu.test(prepared)){
   const starts=answerPassageLineStarts(prepared);
   for(const rule of answerRuleTree(prepared).filter(token=>token.type==='hr')){
    const i=sourcePassage(starts,rule.map[0]),line=rule.map[0]-starts[i];
    const lines=blocks[i].split('\n');
    if(!/^(?: {4,}|\t)[-*_]/u.test(lines[line]||''))continue;
    lines[line]=lines[line].trimStart();blocks[i]=lines.join('\n');
   }
  }
  for(const token of tokens)token.html=answerTokenHtml(token);
  let equation=0;
  function renderChunk(chunk){
   const token=singleToken.exec(chunk.trim());let content;
   if(token&&tokens[token[1]].display)content='<div class="equation" data-reading-explicit-display>'+tokens[token[1]].html+'<span class="equation-number">('+(++equation)+')</span></div>';
   else if(token&&tokens[token[1]].block)content=tokens[token[1]].html;
   else content=root.renderRichText(widenTableHeaders(chunk),false,false,true,references).replace(allTokens,(_,index)=>tokens[index].html);
   return content;
  }
  function passage(content,id){
   return '<section class="passage" id="'+id+'" data-block="'+id+'"'+(lexical?' data-reading-lexical':'')+
    (content?'':' data-reading-hidden="true"')+'><div class="passage-body">'+content+'</div><div class="margin-notes"></div></section>';
  }
  const nodes=root.answerHasContainers(prepared)?answerContainerNodes(prepared):[];
  if(!nodes.length)return blocks.map((chunk,index)=>passage(renderChunk(chunk),escape(prefix)+'-p'+index)).join('\n');

  const passageStarts=[0,...[...prepared.matchAll(/\n\s*\n/gu)].map(match=>match.index+match[0].length)];
  const used=new Map();
  function emit(content,offset){
   const i=sourcePassage(passageStarts,offset),count=used.get(i)||0;
   used.set(i,count+1);
   return passage(content,escape(prefix)+'-p'+i+(count?'-piece'+count:''));
  }
  function textBetween(from,to,wrap){
   const raw=prepared.slice(from,to),pieces=raw.split(/\n\s*\n/gu);
   const starts=[0,...[...raw.matchAll(/\n\s*\n/gu)].map(match=>match.index+match[0].length)];
   return pieces.map((piece,i)=>{
    if(!piece.trim())return '';
    const content=renderChunk(piece.replace(/^\s*\n|\n\s*$/gu,''));
    return wrap?emit(content,from+starts[i]+(piece.search(/\S/u)||0)):content;
   }).join('\n');
  }
  function walk(from,to,children,wrap){
   let position=from,result='';
   for(const node of children){
    result+=textBetween(position,node.start,wrap);
    const cells=node.kind==='columns'?node.children.filter(child=>child.kind==='column'):[];
    if(cells.length<2)result+=walk(node.body,node.close??node.end,node.children,wrap);
    else{
     const raw=prepared.slice(node.start,node.end).trimEnd().replace(allTokens,(_,i)=>tokens[i].raw);
     let html='<div data-reading-columns data-reading-column-source="'+escape(raw)+'" style="--reading-column-count:'+cells.length+'">',at=node.body;
     function remaining(content){if(content.trim())html+='<div class="reading-column-extra">'+content+'</div>';}
     for(const column of node.children){
      remaining(textBetween(at,column.start,false));
      const inner=walk(column.body,column.close??column.end,column.children,false);
      if(column.kind==='column')html+='<div class="reading-column">'+inner+'</div>';
      else remaining(inner);
      at=column.end;
     }
     remaining(textBetween(at,node.close??node.end,false));
     html+='</div>';
     result+=wrap?emit(html,node.start):html;
    }
    position=node.end;
   }
   return result+textBetween(position,to,wrap);
  }
  return walk(0,prepared.length,nodes,true);
 };
})(globalThis);
