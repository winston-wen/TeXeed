'use strict';

// Detach the same control to discard native undo while keeping its event handlers.
function loadComposerDraft(composer, draft) {
  const focused = composer === document.activeElement;
  const parent = composer.parentNode, next = composer.nextSibling;
  composer.remove();
  composer.value = draft;
  parent.insertBefore(composer, next);
  if (focused) composer.focus({ preventScroll: true });
}
