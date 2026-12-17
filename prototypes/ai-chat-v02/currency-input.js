(() => {
  'use strict';
  const option = document.getElementById('replace-currency');
  const key = 'texeed.replaceCurrencySymbols';
  try { option.checked = localStorage.getItem(key) === 'true'; } catch {}
  option.addEventListener('change', () => {
    try { localStorage.setItem(key, String(option.checked)); } catch {}
  });
  const convert = text => option.checked ? text.replace(/\p{Sc}/gu, '$') : text;
  window.texeedTypedText = convert;

  const accepts = field => field instanceof HTMLTextAreaElement && !field.readOnly && !field.disabled &&
    field.matches('#composer, #annotation-input, #reference-comment, .entry-question');
  function insert(field, text) {
    if (document.activeElement === field && document.execCommand('insertText', false, text)) return;
    field.setRangeText(text, field.selectionStart, field.selectionEnd, 'end');
    field.dispatchEvent(new InputEvent('input', {bubbles:true, inputType:'insertText', data:text}));
  }
  document.addEventListener('beforeinput', event => {
    if (!option.checked || !event.cancelable || event.isComposing || event.inputType !== 'insertText' ||
        !event.data || !accepts(event.target)) return;
    const text = convert(event.data);
    if (text === event.data) return;
    event.preventDefault();
    insert(event.target, text);
  }, true);
  // An IME may commit non-cancelable input. Only touch its just-confirmed range.
  document.addEventListener('compositionend', event => {
    const field = event.target;
    if (!option.checked || !event.data || !accepts(field)) return;
    const text = convert(event.data), end = field.selectionEnd, start = end - event.data.length;
    if (text === event.data || start < 0 || field.value.slice(start, end) !== event.data) return;
    field.setSelectionRange(start, end);
    insert(field, text);
  }, true);
})();
