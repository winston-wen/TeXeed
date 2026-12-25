function createConversationStorage(key, storage, serialize) {
 const entries=new WeakMap(), prefix=key+'/body/', positionKey=id=>key+'/position/'+id;
 let committed=new Map(),catalog=null,unreadable=false;
 function attach(c, info) {
  entries.set(c,info);
  for(const field of ['turns','inheritedContext']){
   Object.defineProperty(c,field,{configurable:true,enumerable:true,
    get(){return load(c)[field];},set(value){load(c)[field]=value;}});
  }
 }
 function load(c) {
  const info=entries.get(c);
  if(!info.body){
   const raw=storage.getItem(info.key);
   if(raw===null)throw Error('找不到会话正文');
   info.body=JSON.parse(raw);info.raw=raw;
  }
  return info.body;
 }
 function restore() {
  let state;
  try{catalog=storage.getItem(key);state=JSON.parse(catalog||'null');}catch{unreadable=true;return null;}
  if(state?.conversationStorage!==1)return state;
  for(const c of state.conversations){
   const info={key:c.bodyKey,lastSend:c.bodyLastSend,review:c.bodyReview};delete c.bodyKey;delete c.bodyLastSend;delete c.bodyReview;
   attach(c,info);committed.set(c.id,info.key);
   const pos=storage.getItem(positionKey(c.id));if(pos){
    // A damaged scroll marker must not block recovery of drafts or history.
    try{const reading=JSON.parse(pos);if(Number.isFinite(reading?.top))c.reading=reading;}catch{}
   }
  }
  return state;
 }
 function save(state, changedConversation) {
  if(unreadable)return false;
  // A stale page must not relink an obsolete body or remove another page's draft.
  if(storage.getItem(key)!==catalog)return false;
  const created=[],updates=[],next=new Map();
  try {
   const conversations=state.conversations.map(c=>{
    let info=entries.get(c);
    if(!info){info={body:{turns:c.turns,inheritedContext:c.inheritedContext}};attach(c,info);}
    const header={};
    for(const k of Object.keys(c))if(!['turns','inheritedContext','reading'].includes(k))header[k]=c[k];
    let bodyKey=info.key,last=info.lastSend,review=info.review;
    // A fold only changes one transcript. New or legacy bodies still need an initial key.
    if(info.body&&(!changedConversation||changedConversation===c||!bodyKey)){
     const raw=serialize(info.body);
     if(raw!==info.raw){
      bodyKey=prefix+crypto.randomUUID();storage.setItem(bodyKey,raw);created.push(bodyKey);
      last=lastSend(c);review=c.turns.map(t=>[t.id,t.reviewDraft?.comments?.length||0]);
      updates.push({info,raw,key:bodyKey,lastSend:last,review});
     }
    }
    if(c.reading&&!storage.getItem(positionKey(c.id)))savePosition(c);
    next.set(c.id,bodyKey);return {...header,bodyKey,bodyLastSend:last,bodyReview:review};
   });
   const nextCatalog=JSON.stringify({...state,conversationStorage:1,conversations});
   if(storage.getItem(key)!==catalog){
    for(const k of created)storage.removeItem(k);
    return false;
   }
   storage.setItem(key,nextCatalog);
   catalog=nextCatalog;
  }catch(error){for(const k of created)storage.removeItem(k);throw error;}
  for(const update of updates)Object.assign(update.info,{raw:update.raw,key:update.key,lastSend:update.lastSend,review:update.review});
  for(const [id,k] of committed){if(next.get(id)!==k)storage.removeItem(k);if(!next.has(id))storage.removeItem(positionKey(id));}
  committed=next;
  return true;
 }
 function savePosition(c){storage.setItem(positionKey(c.id),JSON.stringify(c.reading));}
 return {restore,save,savePosition,get unreadable(){return unreadable;},loaded(c){return !entries.has(c)||!!entries.get(c).body;},
  savedTurn(id,turnId){
   // Read the committed snapshot. The active in-memory body can already contain the next question.
   const saved=JSON.parse(storage.getItem(key));
   const header=saved?.conversations?.find(c=>c.id===id);
   if(!header)return;
   const body=saved.conversationStorage===1?JSON.parse(storage.getItem(header.bodyKey)):header;
   return body?.turns?.find(turn=>turn.id===turnId);
  },
  searchTurns(c){
   const info=entries.get(c);
   return info&&!info.body?JSON.parse(storage.getItem(info.key)).turns:c.turns;
  },
  reviewInfo(c,id){
   const info=entries.get(c);
   if(info&&!info.body&&info.review){
    const i=info.review.findIndex(row=>row[0]===id);
    return {index:i+1, comments:i<0?0:info.review[i][1]};
   }
   const i=c.turns.findIndex(turn=>turn.id===id);
   return {index:i+1,comments:c.turns[i]?.reviewDraft?.comments?.length||0};
  },
  cachedLastSend(c){const info=entries.get(c);return info&&!info.body?info.lastSend:undefined;},
  release(c){const info=entries.get(c);if(info?.key){delete info.body;delete info.raw;}}};
}
