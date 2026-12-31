'use strict';

// A question remains attached to the turn that asked it. Confirmation consumes
// only that question's draft and keeps the conversation composer independent.
window.turnDecision=(()=>{
  let completedPointer;
  function consumeActionClick(event,turn){
    if(event.detail>0)completedPointer={turn:turn.id,x:event.clientX,y:event.clientY,time:event.timeStamp};
  }
  function isRemainder(event){
    const click=completedPointer;
    return click&&event.target.closest('.turn')?.id===click.turn&&
      event.timeStamp-click.time<=800&&Math.hypot(event.clientX-click.x,event.clientY-click.y)<=4;
  }
  // The command can disappear between two presses. Don't redirect the
  // remainder of that click sequence to the now-exposed fold surface.
  document.addEventListener('mousedown',event=>{
    if(event.detail>1&&isRemainder(event))event.preventDefault();
  },true);
  document.addEventListener('dblclick',event=>{
    if(!isRemainder(event))return;
    document.querySelector('.app')?.focus({preventScroll:true});
    completedPointer=null;event.preventDefault();event.stopImmediatePropagation();
  },true);
  function recordHtml(item){
    return '<div class="decision-record"><p>'+esc(item.question)+'</p><p>'+esc(item.cancelled?'已结束本轮':'你的回答　'+item.answer)+'</p></div>';
  }
  function html(turn){
    const question=turn.decision;
    if(!question&&!turn.decisions?.length)return '';
    const history=(turn.decisions||[]).map(recordHtml).join('');
    if(!question)return history;
    const value=String(question.draft||''),id=esc(question.id),locked=question.confirmed?' disabled':'';
    const fields=question.options?'<div class="decision-options" role="radiogroup" aria-labelledby="question-'+id+'">'+question.options.map(option=>
      '<label><input type="radio" name="'+id+'" data-decision-input value="'+esc(option)+'"'+(option===value?' checked':'')+locked+'><span>'+esc(option)+'</span></label>').join('')+'</div>':
      '<textarea rows="3" data-decision-input aria-labelledby="question-'+id+'"'+locked+'>'+esc(value)+'</textarea>';
    return history+'<section class="decision-question" aria-labelledby="question-'+id+'" data-decision="'+id+'"><p id="question-'+id+'">'+esc(question.question)+'</p>'+fields+'</section>';
  }
  function footerHtml(turn){
    const question=turn.decision;
    if(!question||question.confirmed)return '';
    const ready=!!question.draft?.trim(),tip=ready?'提交这道题的答案，在本轮继续':'请先填写或选择答案';
    return pendingStatusHtml({pendingStatus:'等待你确认答案'})+'<div class="decision-actions" data-decision="'+esc(question.id)+'">'+
      '<button type="button" data-decision-action="confirm" title="'+tip+'"'+(ready&&!running?'':' disabled')+'>确认并继续</button>'+
      '<button type="button" data-decision-action="cancel"'+(running?' disabled':'')+'>结束本轮</button></div>';
  }
  function showWait(turn){
    const article=document.getElementById(turn.id);
    const segments=article?.querySelector('.segments'),footer=article?.querySelector('.answer-time');
    if(!segments||!footer){renderTurns();return;}
    segments.querySelectorAll(':scope > .decision-record,:scope > .decision-question').forEach(node=>node.remove());
    const answer=segments.querySelector(':scope > .answer-start-divider');
    if(answer)answer.insertAdjacentHTML('beforebegin',html(turn));
    else segments.insertAdjacentHTML('beforeend',html(turn));
    footer.classList.toggle('awaiting-decision',!turn.decision?.confirmed);
    footer.innerHTML=running?.turn===turn?pendingStatusHtml(running):footerHtml(turn);
    alignPendingIndicator();
    updateComposerAction();
  }
  function finish(turn,cancelled=false){
    const question=turn.decision;
    if(!question)return;
    const {decisions,answeredAt,endedAt,incomplete,endReason}=turn;
    turn.decisions=[...(decisions||[]),{question:question.question,answer:cancelled?'':question.draft,cancelled}];
    delete turn.decision;
    // A revision may replace the question or roll back before this event ends.
    queueMicrotask(renderTabs);
    const at=new Date().toISOString();
    if(cancelled){turn.incomplete=true;turn.endReason='user';turn.endedAt=at;delete turn.answeredAt;}
    else {turn.incomplete=false;turn.answeredAt=at;delete turn.endedAt;delete turn.endReason;}
    return ()=>Object.assign(turn,{decision:question,decisions,answeredAt,endedAt,incomplete,endReason});
  }
  function wait(turn,next){
    const old=turn.decision,undo=finish(turn),ending=turn.answeredAt;
    turn.decision=next;delete turn.answeredAt;
    if(persist()){renderTabs();return true;}
    if(undo)undo();else {turn.decision=old;turn.answeredAt=ending;}
    return false;
  }
  function decisionFor(element){
    const form=element.closest('[data-decision]');
    const turn=form&&current().turns.find(t=>t.id===form.closest('.turn')?.id);
    return turn?.decision?.id===form?.dataset.decision&&turn?.decision?turn:null;
  }
  function draftFocus(input){
    if(!input?.matches('[data-decision-input]'))return null;
    const turn=decisionFor(input);
    if(!turn)return null;
    return {input,turnId:turn.id,questionId:turn.decision.id,
      selection:input.matches('textarea')?[input.selectionStart,input.selectionEnd,input.selectionDirection]:null};
  }
  function restoreDraftFocus(focus){
    if(!focus)return;
    const {input,turnId,questionId,selection}=focus;
    const article=document.getElementById(turnId);
    const form=article?.querySelector('.decision-question');
    if(form?.dataset.decision!==questionId)return;
    const replacement=[...form.querySelectorAll('[data-decision-input]')].find(candidate=>
      !candidate.disabled && candidate.tagName===input.tagName && candidate.value===input.value);
    if(!replacement)return;
    replacement.replaceWith(input);
    input.focus({preventScroll:true});
    if(selection)input.setSelectionRange(...selection);
  }
  function requestHistory(conversation,through=conversation.turns.length){
    return structuredClone([...(conversation.inheritedContext||[]),...conversation.turns.slice(0,through).map(item=>({
      id:item.id,question:item.question,answer:turnRevision.snapshot(item),incomplete:!!item.incomplete,
      annotations:item.annotations||[],
      decisions:item.decisions||[],
      ...(item.decision?{pendingQuestion:item.decision.question,options:item.decision.options,
        ...(item.decision.confirmed?{confirmedAnswer:item.decision.draft}:{})}:{}),
      observations:(item.segments||[]).filter(segment=>segment.kind==='activity'&&segment.details)
        .map(segment=>({text:segment.text,details:segment.details}))
    }))]);
  }
  function resume(conversation,turn){
    const question=turn.decision,viewVersion=readingRestoreVersion;
    const continuation={history:requestHistory(conversation,conversation.turns.indexOf(turn)+1),question:question.question,answer:question.draft};
    const job={turn,timers:[],continuation};
    requests.set(conversation.id,job);
    const complete=()=>{
      if(requests.get(conversation.id)!==job)return;
      requests.delete(conversation.id);
      // Off-screen revision playback needs its own conversation's rendered passages.
      // Reopening that tab restores the confirmed request from the saved question.
      const visible=current()===conversation;
      if(question.task&&!visible)return;
      if(visible){running=null;setBusy(false);}
      delete question.confirmed;
      if(question.task){
        const target=conversation.turns.find(t=>t.id===question.task.turnId);
        if(target)turnRevision.askAi(target,continuation.answer,null,turn,viewVersion);
        if(turn.decision===question){persist();showWait(turn);}
        return;
      }
      const previous=turn.answer,previousHtml=turn.answerHtml,undo=finish(turn);
      const reply=question.results?.[question.options?.indexOf(continuation.answer)]||'已收到你的回答。';
      turn.answer=[previous,reply].filter(Boolean).join('\n\n');
      delete turn.answerHtml;
      if(!persist()){undo();turn.answer=previous;turn.answerHtml=previousHtml;}
      if(visible){
        const area=$('reader'),follow=readingEndPinned()||area.scrollHeight-area.scrollTop-area.clientHeight<=2;
        renderTurns(true);
        if(follow&&!turn.decision&&conversation.turns.at(-1)===turn)scrollAnswerStart(turn);
      }
    };
    if($('playback-mode').value==='compression')replayCompression(conversation,job,complete);
    else job.timers.push(setTimeout(complete,playbackResponseMs));
    return job;
  }
  function restore(conversation){
    const turn=conversation.turns.find(t=>t.decision?.confirmed&&!t.decision.interrupted);
    if(turn){
      if(profileForPlayback(turn))return resume(conversation,turn);
      const {incomplete,endReason,endedAt}=turn;
      turn.decision.interrupted=true;
      turn.incomplete=true;turn.endReason='program';turn.endedAt=new Date().toISOString();
      if(!persist()){
        delete turn.decision.interrupted;
        Object.assign(turn,{incomplete,endReason,endedAt});
      }
    }
  }
  function interrupt(turn){
    if(!turn.decision?.confirmed)return false;
    turn.decision.interrupted=true;
    return true;
  }
  function startContinuation(conversation,turn,button){
    const footer=button.closest('.turn-footer');
    footer?.focus({preventScroll:true});
    running=resume(conversation,turn);setBusy(true);showWait(turn);
    if(document.activeElement===footer)document.querySelector('.app')?.focus({preventScroll:true});
  }
  function retry(conversation,turn,event){
    const question=turn.decision;
    if(!question?.interrupted||running||!profileForPlayback(turn))return;
    delete question.interrupted;
    if(!persist()){question.interrupted=true;return;}
    consumeActionClick(event,turn);
    status('');
    startContinuation(conversation,turn,event.target);
  }
  document.addEventListener('input',event=>{
    if(!event.target.matches('[data-decision-input]'))return;
    const turn=decisionFor(event.target);
    if(!turn||turn.decision.confirmed)return;
    turn.decision.draft=event.target.value;persist();
    const confirm=event.target.closest('.turn').querySelector('[data-decision-action=confirm]');
    if(confirm){
      confirm.disabled=!!running||!event.target.value.trim();
      confirm.title=confirm.disabled?'请先填写或选择答案':'提交这道题的答案，在本轮继续';
    }
  });
  document.addEventListener('click',event=>{
    const button=event.target.closest('[data-decision-action]');
    if(!button)return;
    const turn=decisionFor(button);
    if(!turn||turn.decision.confirmed)return;
    const question=turn.decision,cancelled=button.dataset.decisionAction==='cancel';
    if(!cancelled){
      if(!question.draft?.trim()||(question.options&&!question.options.includes(question.draft)))return;
      if(running){status('请等待当前请求结束再确认。');return;}
      if(!profileForPlayback(turn))return;
      question.confirmed=true;
      if(!persist()){delete question.confirmed;return;}
      consumeActionClick(event,turn);
      startContinuation(current(),turn,button);
      return;
    }
    end(turn,event);
  });
  function end(turn,event){
    if(running||!turn.decision||turn.decision.confirmed)return;
    const undo=finish(turn,true);
    if(!persist()){undo();return;}
    if(event)consumeActionClick(event,turn);
    document.querySelector('.app')?.focus({preventScroll:true});
    renderTurns();
  }
  return {html,footerHtml,finish,end,wait,showWait,restore,interrupt,retry,requestHistory,draftFocus,restoreDraftFocus};
})();
