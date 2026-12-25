'use strict';

const composerCaretEdits = new WeakMap();

// Replacing an explicit range selects it before the native text edit. Keep
// the user's previous selection when Undo returns to that exact draft.
function replaceComposerRange(composer, start, end, text) {
  let history = composerCaretEdits.get(composer);
  if (!history) {
    history = [];
    composerCaretEdits.set(composer, history);
    if (!composer.dataset.tracksCommandCaret) {
      composer.dataset.tracksCommandCaret = 'true';
      let beforeUndo;
      composer.addEventListener('beforeinput', e => {
        beforeUndo = e.inputType === 'historyUndo' ? composer.value : undefined;
      });
      composer.addEventListener('input', e => {
        if (e.inputType !== 'historyUndo' || beforeUndo == null) return;
        const value = composer.value;
        const edit = composerCaretEdits.get(composer)?.findLast(item => item.after === beforeUndo && item.before === value);
        if (edit) composer.setSelectionRange(edit.start, edit.end, edit.direction);
        beforeUndo = undefined;
      });
    }
  }
  const edit = { before: composer.value, start: composer.selectionStart, end: composer.selectionEnd,
    direction: composer.selectionDirection };
  composer.setSelectionRange(start,end);
  if (document.execCommand('insertText',false,text)) {
    edit.after = composer.value;
    history.push(edit);
    if (history.length > 8) history.shift();
  } else {
    composer.setRangeText(text,start,end,'end');
    composer.dispatchEvent(new Event('input',{bubbles:true}));
  }
}

// Detach the same control to discard native undo while keeping its event handlers.
function loadComposerDraft(composer, draft) {
  composerCaretEdits.delete(composer);
  const focused = composer === document.activeElement;
  const parent = composer.parentNode, next = composer.nextSibling;
  composer.remove();
  composer.value = draft;
  parent.insertBefore(composer, next);
  if (focused) composer.focus({ preventScroll: true });
}
